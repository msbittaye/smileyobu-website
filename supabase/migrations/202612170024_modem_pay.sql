-- SmileYobu · SQL 024: Modem Pay (mobile money and bank card).
-- The customer pays on Modem Pay's checkout page; Modem Pay tells our server (webhook);
-- the server checks the signature and marks the delivery paid – no Dispatch approval.
-- If a paid delivery is cancelled, the server asks Modem Pay to refund it automatically.
-- Works in Modem Pay TEST mode first (sk_test key: no real money). Safe to run again.
-- Needs SQL 017 (push secret in the Vault) – the refund call reuses that secret.

begin;

-- One row per payment attempt. Phones can read their own; only the server writes.
create table if not exists public.payments (
  id uuid primary key default gen_random_uuid(),
  delivery_id uuid not null references public.deliveries(id) on delete cascade,
  customer_id uuid not null,
  provider text not null default 'modempay',
  method text,                      -- 'Mobile Money' or 'Bank Card' (what the customer chose)
  amount_gmd numeric not null,
  test_mode boolean not null default true,
  status text not null default 'pending',   -- pending · paid · failed · refund_requested · refunded · refund_failed
  intent_id text,
  intent_secret text,
  payment_link text,
  transaction_id text,
  transaction_reference text,
  paid_with text,                   -- wave, afrimoney, qmoney, card … (from Modem Pay)
  refund_message text,
  created_at timestamptz not null default now(),
  paid_at timestamptz,
  refund_requested_at timestamptz,
  refunded_at timestamptz,
  raw jsonb not null default '{}'::jsonb
);
create index if not exists payments_delivery_idx on public.payments(delivery_id);
create unique index if not exists payments_transaction_uidx on public.payments(transaction_id) where transaction_id is not null;
alter table public.payments enable row level security;
drop policy if exists payments_own_read on public.payments;
create policy payments_own_read on public.payments for select to authenticated using (customer_id = auth.uid());

alter table public.deliveries add column if not exists refund_status text;
alter table public.deliveries add column if not exists refunded_at timestamptz;

-- Called only by the "payments" Edge Function after a verified Modem Pay webhook.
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
  update public.payments set status = 'paid', paid_at = now(), transaction_id = p_tx_id,
    transaction_reference = p_tx_ref, paid_with = p_paid_with, test_mode = coalesce(p_test, test_mode),
    raw = coalesce(p_raw, '{}'::jsonb)
   where id = p.id;

  select * into d from public.deliveries where id = p.delivery_id for update;
  if d.status = 'cancelled' then
    -- Paid after cancelling: give it straight back.
    update public.payments set status = 'refund_requested', refund_requested_at = now() where id = p.id;
    perform public.spectrum_request_refund(p.id);
    return jsonb_build_object('ok', true, 'message', 'delivery cancelled – refund requested');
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

-- Asks the "payments" Edge Function to refund one payment (runs in the background).
create or replace function public.spectrum_request_refund(p_payment uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_secret text;
begin
  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'smileyobu_push_secret';
  if v_secret is null then return; end if;
  perform net.http_post(
    url := 'https://bvktrpyefynrjqrabxas.supabase.co/functions/v1/payments',
    body := jsonb_build_object('action', 'refund', 'payment_id', p_payment),
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', v_secret));
exception when others then null;
end;
$$;
revoke all on function public.spectrum_request_refund(uuid) from public, anon, authenticated;

-- Any cancellation (customer, no-show, Dispatch) of a paid Modem Pay delivery → automatic refund.
create or replace function public.spectrum_refund_on_cancel()
returns trigger language plpgsql security definer set search_path = '' as $$
declare p public.payments;
begin
  if new.status = 'cancelled' and old.status is distinct from 'cancelled' then
    for p in select * from public.payments where delivery_id = new.id and status = 'paid' loop
      update public.payments set status = 'refund_requested', refund_requested_at = now() where id = p.id;
      perform public.spectrum_request_refund(p.id);
    end loop;
    if found then
      update public.deliveries set refund_status = 'requested' where id = new.id;
      perform public.spectrum_push(new.customer_id, 'Refund on its way',
        format('%s was cancelled. Your payment is being refunded to the account you paid from.', new.reference),
        jsonb_build_object('kind', 'delivery', 'delivery_id', new.id));
    end if;
  end if;
  return null;
end;
$$;
drop trigger if exists deliveries_refund_on_cancel on public.deliveries;
create trigger deliveries_refund_on_cancel
  after update of status on public.deliveries
  for each row execute function public.spectrum_refund_on_cancel();

-- Customer: what to show on the delivery screen (pay button, paid, refund).
create or replace function public.customer_payment(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare d public.deliveries; p public.payments;
begin
  select * into d from public.deliveries where id = p_delivery and customer_id = auth.uid();
  if not found then raise exception 'Delivery not found'; end if;
  select * into p from public.payments where delivery_id = d.id order by created_at desc limit 1;
  return jsonb_build_object(
    'method', d.payment_method_preference,
    'timing', public.spectrum_timing(d.payment_timing_preference),
    'amount', d.estimated_fee_gmd,
    'status', d.status,
    'payment_status', d.payment_status,
    'paid_via', d.paid_via, 'paid_at', d.paid_at,
    'refund_status', d.refund_status, 'refunded_at', d.refunded_at,
    'attempt', case when p.id is null then null else jsonb_build_object(
      'status', p.status, 'test_mode', p.test_mode, 'paid_with', p.paid_with,
      'refund_message', p.refund_message, 'created_at', p.created_at) end);
end;
$$;
revoke all on function public.customer_payment(uuid) from public, anon;
grant execute on function public.customer_payment(uuid) to authenticated;

commit;

-- Checks: expect 1 · 1 · true.
select 'Refund-on-cancel rule (expect 1)' as item, count(*)::text as result from pg_trigger where tgname = 'deliveries_refund_on_cancel'
union all
select 'Payments table ready (expect 1)', count(*)::text from information_schema.tables where table_schema = 'public' and table_name = 'payments'
union all
select 'Push/refund secret present (expect true)', (count(*) > 0)::text from vault.decrypted_secrets where name = 'smileyobu_push_secret';
