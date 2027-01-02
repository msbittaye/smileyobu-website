-- SmileYobu SQL 73 (29 Dec 2026). Needs SQL 72. Safe to run again.
-- The rider paid the shop, and the customer did not pay him back (owner's decision): SmileYobu pays the rider
-- (added to what he is owed), and the customer cannot choose "I will pay the rider back" until he has paid.
begin;

create or replace function pg_temp.patch(p_function regprocedure, p_from text, p_to text)
returns void language plpgsql as $$
declare v text := replace(pg_get_functiondef(p_function), chr(13), '');
begin
  p_from := replace(p_from, chr(13), ''); p_to := replace(p_to, chr(13), '');
  if position(p_to in v) > 0 then return; end if;              -- already done
  if position(p_from in v) = 0 then raise exception 'SQL 73: part not found in %: %', p_function, p_from; end if;
  execute replace(v, p_from, p_to);
end;
$$;

alter table public.deliveries
  add column if not exists goods_unpaid_at timestamptz,
  add column if not exists goods_unpaid_rider uuid,
  add column if not exists goods_settled_at timestamptz;
create index if not exists deliveries_goods_unpaid on public.deliveries (customer_id) where goods_unpaid_at is not null;

-- What this customer still owes SmileYobu for goods.
create or replace function public.spectrum_goods_debt(p_customer uuid)
returns numeric language sql stable security definer set search_path = '' as $$
  select coalesce(sum(d.goods_amount_gmd), 0) from public.deliveries d
   where d.customer_id = p_customer and d.goods_unpaid_at is not null and d.goods_settled_at is null;
$$;

create or replace function public.spectrum_goods(p jsonb)
returns text language plpgsql stable security definer set search_path = '' as $$
declare v_amount numeric;
begin
  if coalesce(p->>'goods_payment', '') = '' then return null; end if;
  if p->>'goods_payment' not in ('send_first', 'pay_back') then raise exception 'Please say who pays the shop'; end if;
  v_amount := (p->>'goods_amount_gmd')::numeric;
  if v_amount is null or v_amount <= 0 then raise exception 'Please enter the price of what we collect'; end if;
  if v_amount > public.spectrum_goods_max() then
    raise exception 'The rider can pay at most D% at the shop. Please pay the shop yourself', public.spectrum_goods_max();
  end if;
  if p->>'goods_payment' = 'pay_back' and public.spectrum_goods_debt(auth.uid()) > 0 then
    raise exception 'You still owe D% for an earlier order. Please pay SmileYobu first, or choose another answer', public.spectrum_goods_debt(auth.uid());
  end if;
  return p->>'goods_payment';
end;
$$;

-- Dispatch: 'unpaid' = the customer did not pay the rider back · 'paid_us' = the customer has paid SmileYobu ·
-- 'undo' = a mistake, or the rider got his money from the customer after all.
create or replace function public.dispatch_goods(p_delivery uuid, p_action text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := public.spectrum_require_dispatch();
  d public.deliveries;
  v_rider uuid;
begin
  select * into d from public.deliveries where id = p_delivery for update;
  if not found or d.goods_payment is distinct from 'pay_back' then raise exception 'The rider paid nothing for this delivery'; end if;
  if p_action = 'unpaid' then
    if d.goods_unpaid_at is not null then return jsonb_build_object('ok', true, 'message', 'Already noted'); end if;
    if d.collected_at is null then raise exception 'The rider has not collected the goods yet'; end if;
    select o.rider_id into v_rider from public.delivery_offers o
     where o.delivery_id = d.id and o.status in ('accepted', 'completed', 'released') order by o.decided_at desc nulls last limit 1;
    if v_rider is null then raise exception 'No rider found for this delivery'; end if;
    update public.deliveries set goods_unpaid_at = now(), goods_unpaid_rider = v_rider, goods_settled_at = null, updated_at = now() where id = d.id;
  elsif p_action = 'paid_us' then
    if d.goods_unpaid_at is null or d.goods_settled_at is not null then raise exception 'Nothing is open for this delivery'; end if;
    update public.deliveries set goods_settled_at = now(), updated_at = now() where id = d.id;
  elsif p_action = 'undo' then
    if d.goods_unpaid_at is null then raise exception 'Nothing is open for this delivery'; end if;
    if d.goods_settled_at is not null then raise exception 'The customer has already paid SmileYobu for this'; end if;
    update public.deliveries set goods_unpaid_at = null, goods_unpaid_rider = null, updated_at = now() where id = d.id;
  else
    raise exception 'Unknown action';
  end if;
  perform public.spectrum_log_event(d.id, 'goods_' || p_action, null, null, jsonb_build_object('amount', d.goods_amount_gmd, 'by', v_uid));
  return jsonb_build_object('ok', true, 'message', case p_action
    when 'unpaid' then 'Saved. D' || round(d.goods_amount_gmd) || ' is added to what we owe the rider'
    when 'paid_us' then 'Saved. The customer can use it again' else 'Undone' end);
end;
$$;

-- SmileYobu owes the rider this money, like his earnings.
select pg_temp.patch('public.spectrum_rider_money(uuid)',
  E'      coalesce((select sum(amount_gmd) from public.cash_handins where rider_id = p_rider), 0) as handed_in,',
  E'      coalesce((select sum(g.goods_amount_gmd) from public.deliveries g where g.goods_unpaid_rider = p_rider and g.goods_unpaid_at is not null), 0) as goods_back,\n'
  || E'      coalesce((select sum(amount_gmd) from public.cash_handins where rider_id = p_rider), 0) as handed_in,');
select pg_temp.patch('public.spectrum_rider_money(uuid)',
  E'''owed'', greatest(0, s.earned - s.paid_out),',
  E'''goods_back'', s.goods_back, ''owed'', greatest(0, s.earned + s.goods_back - s.paid_out),');

select pg_temp.patch('public.staff_money()',
  E'    ''return_charges'', coalesce(',
  E'    ''goods_debts'', coalesce((select jsonb_agg(jsonb_build_object(''id'', g.id, ''reference'', g.reference,\n'
  || E'          ''customer_name'', c.full_name, ''customer_phone'', c.phone, ''amount'', g.goods_amount_gmd, ''at'', g.goods_unpaid_at) order by g.goods_unpaid_at desc)\n'
  || E'      from public.deliveries g join public.profiles c on c.id = g.customer_id\n'
  || E'     where g.goods_unpaid_at is not null and g.goods_settled_at is null), ''[]''::jsonb),\n'
  || E'    ''return_charges'', coalesce(');

select pg_temp.patch('public.spectrum_stop_json(public.deliveries, boolean)',
  E'''goods_amount_gmd'', d.goods_amount_gmd) end;',
  E'''goods_amount_gmd'', d.goods_amount_gmd,\n      ''goods_unpaid_at'', d.goods_unpaid_at, ''goods_settled_at'', d.goods_settled_at) end;');

revoke all on function public.spectrum_goods_debt(uuid) from public, anon, authenticated;
revoke all on function public.spectrum_goods(jsonb) from public, anon, authenticated;
revoke all on function public.dispatch_goods(uuid, text) from public, anon;
grant execute on function public.dispatch_goods(uuid, text) to authenticated;

commit;

notify pgrst, 'reload schema';

-- Check: expect 2 x OK.
select 'SmileYobu pays the rider back' as "check", case when pg_get_functiondef('public.spectrum_rider_money(uuid)'::regprocedure) like '%goods_back%earned + s.goods_back%'
  and pg_get_functiondef('public.staff_money()'::regprocedure) like '%goods_debts%' then 'OK' else 'PROBLEM' end as result
union all select 'Customer who did not pay is blocked', case when pg_get_functiondef('public.spectrum_goods(jsonb)'::regprocedure) like '%spectrum_goods_debt%'
  and to_regprocedure('public.dispatch_goods(uuid,text)') is not null then 'OK' else 'PROBLEM' end;
