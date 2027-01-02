-- SmileYobu · SQL 026: the customer can change how and when they pay until it is paid
-- (e.g. "I can't pay at pickup – I'll pay at drop-off", or "no mobile money – I'll pay cash").
-- Rules: not after payment; not on a cancelled or delivered booking; cash can't be "Pay now";
-- "Pay at pickup" can't be chosen once the parcel is collected. The rider is told at once.
-- In the database "Pay at delivery" is kept; the app shows it as "Pay at drop-off". Safe to run again.

begin;

create or replace function public.customer_change_payment(p_delivery uuid, p_method text, p_timing text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  d public.deliveries;
  v_rider uuid;
  v_label text;
begin
  if auth.uid() is null then raise exception 'Please sign in'; end if;
  if p_timing = 'Pay at drop-off' then p_timing := 'Pay at delivery'; end if;
  if p_method not in ('Cash', 'Mobile Money', 'Bank Card') then raise exception 'Choose Cash, Mobile Money or Bank Card'; end if;
  if p_timing not in ('Pay now', 'Pay at pickup', 'Pay at delivery') then raise exception 'Choose when you will pay'; end if;
  if p_method = 'Cash' and p_timing = 'Pay now' then
    raise exception 'Cash is paid to the rider. Choose Pay at pickup or Pay at drop-off';
  end if;

  select * into d from public.deliveries where id = p_delivery and customer_id = auth.uid() for update;
  if not found then raise exception 'Delivery not found'; end if;
  if d.status in ('cancelled', 'delivered') then raise exception 'This delivery is already finished'; end if;
  if d.payment_status = 'paid' then raise exception 'This delivery is already paid, so the payment cannot be changed'; end if;
  if p_timing = 'Pay at pickup' and d.status in ('collected', 'on_the_way') then
    raise exception 'The parcel has already been collected. Choose Pay now or Pay at drop-off';
  end if;
  if d.payment_method_preference = p_method
     and public.spectrum_timing(d.payment_timing_preference) = p_timing then
    return jsonb_build_object('ok', true, 'message', 'Nothing has changed');
  end if;

  update public.deliveries
     set payment_method_preference = p_method, payment_timing_preference = p_timing, updated_at = now()
   where id = d.id;
  -- An unfinished Modem Pay checkout is set aside (if it is still paid, it still counts).
  update public.payments set status = 'replaced' where delivery_id = d.id and status = 'pending';

  v_label := p_method || ' · ' || case p_timing when 'Pay at delivery' then 'Pay at drop-off' else p_timing end;
  perform public.spectrum_log_event(d.id, 'payment_changed_by_customer', d.status, d.status,
    jsonb_build_object('from', d.payment_method_preference || ' · ' || public.spectrum_timing(d.payment_timing_preference),
                       'to', v_label));

  select o.rider_id into v_rider from public.delivery_offers o
   where o.delivery_id = d.id and o.status = 'accepted' order by o.offered_at desc limit 1;
  if v_rider is not null then
    perform public.spectrum_push(v_rider, 'Payment changed',
      format('%s · The customer will now pay: %s.', d.reference, v_label),
      jsonb_build_object('kind', 'rider', 'delivery_id', d.id));
  end if;
  return jsonb_build_object('ok', true, 'message', 'Payment changed to ' || v_label);
end;
$$;
revoke all on function public.customer_change_payment(uuid, text, text) from public, anon;
grant execute on function public.customer_change_payment(uuid, text, text) to authenticated;

commit;

select 'Change-payment function (expect 1)' as item, count(*)::text as result
  from pg_proc where proname = 'customer_change_payment';
