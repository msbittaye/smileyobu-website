-- SmileYobu pilot · Item 3: cash hand-in and rider payouts.
-- Run once in the Supabase SQL Editor (Spectrum Delivery Dev). Safe to run again.
-- Nothing is deleted, so no "destructive" warning is expected.
--
-- Rules (handover document): riders hand in ALL cash they collect; their earnings are paid
-- to them separately. Return charges (half the delivery charge) are collected afterwards.
--   * Dispatch records cash a rider hands in (Dispatch receives the money).
--   * Only an admin records a payout to a rider (money leaves SmileYobu).
--   * Dispatch marks a return charge as received.
-- Amounts per rider are worked out from the deliveries, so they always add up:
--   cash to hand in = cash collected - cash handed in
--   earnings owed   = earnings - payouts

begin;

create table if not exists public.cash_handins (
  id uuid primary key default gen_random_uuid(),
  rider_id uuid not null references public.riders(user_id),
  amount_gmd numeric not null check (amount_gmd > 0),
  note text,
  received_by uuid references auth.users(id),
  created_at timestamptz not null default now()
);
create table if not exists public.rider_payouts (
  id uuid primary key default gen_random_uuid(),
  rider_id uuid not null references public.riders(user_id),
  amount_gmd numeric not null check (amount_gmd > 0),
  method text not null,
  reference text,
  note text,
  paid_by uuid references auth.users(id),
  created_at timestamptz not null default now()
);
alter table public.cash_handins enable row level security;
alter table public.rider_payouts enable row level security;
revoke all on table public.cash_handins from anon, authenticated;
revoke all on table public.rider_payouts from anon, authenticated;

alter table public.deliveries
  add column if not exists return_fee_paid_at timestamptz,
  add column if not exists return_fee_received_by uuid;

-- One rider's money, in one answer.
create or replace function public.spectrum_rider_money(p_rider uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  with done as (
    select d.*, o.rider_id
      from public.delivery_offers o
      join public.deliveries d on d.id = o.delivery_id
     where o.rider_id = p_rider and o.status in ('accepted', 'completed')
  ), sums as (
    select
      coalesce((select sum(coalesce(final_paid_gmd, estimated_fee_gmd)) from done where paid_via = 'cash'), 0) as cash_collected,
      coalesce((select sum(public.spectrum_rider_share(p_rider,
                  case when handover_type = 'returned' then coalesce(return_fee_gmd, 0) else estimated_fee_gmd end))
                  from done where status = 'delivered'), 0) as earned,
      coalesce((select sum(amount_gmd) from public.cash_handins where rider_id = p_rider), 0) as handed_in,
      coalesce((select sum(amount_gmd) from public.rider_payouts where rider_id = p_rider), 0) as paid_out
  )
  select jsonb_build_object(
    'rider_id', p_rider,
    'cash_collected', s.cash_collected, 'handed_in', s.handed_in,
    'cash_to_hand_in', greatest(0, s.cash_collected - s.handed_in),
    'earned', s.earned, 'paid_out', s.paid_out,
    'owed', greatest(0, s.earned - s.paid_out),
    'history', coalesce((select jsonb_agg(h order by h->>'at' desc) from (
        select jsonb_build_object('kind', 'handin', 'amount', c.amount_gmd, 'note', c.note, 'at', c.created_at) as h
          from public.cash_handins c where c.rider_id = p_rider
        union all
        select jsonb_build_object('kind', 'payout', 'amount', p.amount_gmd, 'method', p.method,
                                  'reference', p.reference, 'note', p.note, 'at', p.created_at)
          from public.rider_payouts p where p.rider_id = p_rider
      ) x), '[]'::jsonb))
  from sums s;
$$;

-- Rider: my cash and pay.
create or replace function public.rider_money()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid uuid := public.spectrum_require_rider();
begin
  return public.spectrum_rider_money(v_uid);
end;
$$;

-- Dispatch / admin: every rider's money, and return charges still to collect.
create or replace function public.staff_money()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid uuid := public.spectrum_require_dispatch();
begin
  return jsonb_build_object(
    'is_admin', exists (select 1 from public.user_roles ur where ur.user_id = auth.uid() and ur.role = 'admin'),
    'riders', coalesce((select jsonb_agg(public.spectrum_rider_money(r.user_id) || jsonb_build_object(
          'name', coalesce(nullif(btrim(r.display_name), ''), p.full_name),
          'payout_method', a.payout_method, 'payout_bank', a.payout_bank,
          'payout_name', a.payout_name, 'payout_number', a.payout_number)
        order by coalesce(nullif(btrim(r.display_name), ''), p.full_name))
      from public.riders r
      join public.profiles p on p.id = r.user_id
      left join public.rider_applications a on a.user_id = r.user_id
     where r.approved_at is not null), '[]'::jsonb),
    'return_charges', coalesce((select jsonb_agg(jsonb_build_object(
          'id', d.id, 'reference', d.reference, 'sender_name', d.sender_name,
          'amount', d.return_fee_gmd, 'returned_at', d.returned_at) order by d.returned_at desc)
      from public.deliveries d
     where d.handover_type = 'returned' and d.return_fee_gmd > 0 and d.return_fee_paid_at is null), '[]'::jsonb));
end;
$$;

-- Dispatch: cash handed in by a rider.
create or replace function public.dispatch_record_handin(p_rider uuid, p_amount numeric, p_note text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := public.spectrum_require_dispatch();
  v_due numeric;
begin
  v_due := (public.spectrum_rider_money(p_rider)->>'cash_to_hand_in')::numeric;
  if p_amount is null or p_amount <= 0 then raise exception 'Enter the amount received'; end if;
  if p_amount > v_due then raise exception 'This rider only holds D% to hand in', v_due; end if;
  insert into public.cash_handins (rider_id, amount_gmd, note, received_by)
  values (p_rider, p_amount, nullif(btrim(coalesce(p_note, '')), ''), v_uid);
  return jsonb_build_object('ok', true, 'message', 'Cash hand-in recorded');
end;
$$;

-- Admin: earnings paid to a rider.
create or replace function public.admin_record_payout(p_rider uuid, p_amount numeric, p_method text, p_reference text, p_note text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := public.spectrum_require_admin();
  v_owed numeric;
begin
  v_owed := (public.spectrum_rider_money(p_rider)->>'owed')::numeric;
  if p_amount is null or p_amount <= 0 then raise exception 'Enter the amount paid'; end if;
  if p_amount > v_owed then raise exception 'This rider is owed only D%', v_owed; end if;
  if coalesce(btrim(p_method), '') = '' then raise exception 'Choose how it was paid'; end if;
  insert into public.rider_payouts (rider_id, amount_gmd, method, reference, note, paid_by)
  values (p_rider, p_amount, btrim(p_method), nullif(btrim(coalesce(p_reference, '')), ''),
          nullif(btrim(coalesce(p_note, '')), ''), v_uid);
  return jsonb_build_object('ok', true, 'message', 'Payout recorded');
end;
$$;

-- Dispatch: the sender paid the return charge.
create or replace function public.dispatch_return_fee_received(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := public.spectrum_require_dispatch();
begin
  update public.deliveries set return_fee_paid_at = now(), return_fee_received_by = v_uid, updated_at = now()
   where id = p_delivery and handover_type = 'returned' and return_fee_paid_at is null;
  if not found then raise exception 'Nothing to collect for this delivery'; end if;
  return jsonb_build_object('ok', true, 'message', 'Return charge received');
end;
$$;

revoke all on function public.spectrum_rider_money(uuid) from public, anon, authenticated;
revoke all on function public.rider_money() from public, anon;
revoke all on function public.staff_money() from public, anon;
revoke all on function public.dispatch_record_handin(uuid, numeric, text) from public, anon;
revoke all on function public.admin_record_payout(uuid, numeric, text, text, text) from public, anon;
revoke all on function public.dispatch_return_fee_received(uuid) from public, anon;
grant execute on function public.rider_money() to authenticated;
grant execute on function public.staff_money() to authenticated;
grant execute on function public.dispatch_record_handin(uuid, numeric, text) to authenticated;
grant execute on function public.admin_record_payout(uuid, numeric, text, text, text) to authenticated;
grant execute on function public.dispatch_return_fee_received(uuid) to authenticated;

commit;

-- Check: the test rider's money (cash to hand in should equal the cash deliveries done so far).
select r.display_name, public.spectrum_rider_money(r.user_id) - 'history' as money
  from public.riders r where r.approved_at is not null;
