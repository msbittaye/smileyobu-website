-- SmileYobu · SQL 030: fix "duplicate key … payments_transaction_uidx".
-- Modem Pay's check gave no transaction id, so an empty id was saved twice and the second
-- payment could not be marked paid. Empty ids are now stored as "none". Safe to run again.

begin;

update public.payments set transaction_id = null where btrim(coalesce(transaction_id, '')) = '';
update public.payments set transaction_reference = null where btrim(coalesce(transaction_reference, '')) = '';

create or replace function public.spectrum_payment_succeeded(
  p_payment uuid, p_amount numeric, p_tx_id text, p_tx_ref text, p_paid_with text, p_test boolean, p_raw jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  p public.payments;
  d public.deliveries;
begin
  select * into p from public.payments where id = p_payment for update;
  if not found then return jsonb_build_object('ok', false, 'message', 'payment not found'); end if;
  if p.status = 'paid' then return jsonb_build_object('ok', true, 'message', 'already paid'); end if;
  if coalesce(p_amount, 0) < p.amount_gmd then
    update public.payments set status = 'failed', raw = coalesce(p_raw, '{}'::jsonb),
      refund_message = format('Paid %s but %s was due', p_amount, p.amount_gmd) where id = p.id;
    return jsonb_build_object('ok', false, 'message', 'amount too low');
  end if;
  update public.payments set status = 'paid', paid_at = now(), transaction_id = nullif(btrim(p_tx_id), ''),
    transaction_reference = nullif(btrim(p_tx_ref), ''), paid_with = p_paid_with, test_mode = coalesce(p_test, test_mode),
    raw = coalesce(p_raw, '{}'::jsonb)
   where id = p.id;

  select * into d from public.deliveries where id = p.delivery_id for update;
  if d.status = 'cancelled' then
    -- Paid after cancelling: give it straight back.
    update public.payments set status = 'refund_requested', refund_requested_at = now() where id = p.id;
    perform public.spectrum_request_refund(p.id);
    return jsonb_build_object('ok', true, 'message', 'delivery cancelled – refund requested');
  end if;
  if d.payment_status = 'paid' then
    -- Paid twice (e.g. the payment page was opened again): give the extra payment back.
    update public.payments set status = 'refund_requested', refund_requested_at = now(),
      refund_message = 'Paid twice – the extra payment is refunded automatically' where id = p.id;
    perform public.spectrum_request_refund(p.id);
    perform public.spectrum_log_event(d.id, 'duplicate_payment_refunded', d.status, d.status,
      jsonb_build_object('amount', p_amount, 'transaction', p_tx_ref, 'test_mode', p_test));
    perform public.spectrum_push(d.customer_id, 'You paid twice – refund on its way',
      format('%s · The extra D%s goes back to the account you paid from.', d.reference, p.amount_gmd),
      jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
    return jsonb_build_object('ok', true, 'message', 'duplicate – refund requested');
  end if;
  if d.payment_status is distinct from 'paid' then
    update public.deliveries
       set payment_status = 'paid', paid_at = now(),
           paid_via = case when coalesce(p_test, true) then 'modempay_test' else 'modempay' end,
           final_paid_gmd = p.amount_gmd, updated_at = now()
     where id = d.id;
    perform public.spectrum_log_event(d.id, 'payment_confirmed_modempay', d.status, d.status,
      jsonb_build_object('amount', p_amount, 'with', p_paid_with, 'test_mode', p_test, 'transaction', p_tx_ref));
    perform public.spectrum_push(d.customer_id, 'Payment received',
      format('%s · D%s paid%s. Thank you!', d.reference, p.amount_gmd, case when p_test then ' (TEST)' else '' end),
      jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
  end if;
  return jsonb_build_object('ok', true, 'message', 'marked paid');
end;
$$;
revoke all on function public.spectrum_payment_succeeded(uuid, numeric, text, text, text, boolean, jsonb) from public, anon, authenticated;
grant execute on function public.spectrum_payment_succeeded(uuid, numeric, text, text, text, boolean, jsonb) to service_role;

commit;

select 'Payments waiting to be confirmed' as item, count(*)::text as result
  from public.payments where status in ('pending', 'replaced');
