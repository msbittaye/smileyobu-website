-- SmileYobu SQL 72 (29 Dec 2026). Needs SQL 71. Safe to run again.
-- "Bring it to me": the shop is not always paid yet. The customer sends the rider the money first, or pays the
-- rider back at the drop-off (at most D1,000). The rider sees it before he accepts. This money is only between
-- the customer and the rider: it is not part of the delivery price, the earnings or the cash to hand in.
begin;

create or replace function pg_temp.patch(p_function regprocedure, p_from text, p_to text, p_from2 text default null, p_to2 text default null)
returns void language plpgsql as $$
declare v text := replace(pg_get_functiondef(p_function), chr(13), '');
begin
  p_from := replace(p_from, chr(13), ''); p_to := replace(p_to, chr(13), '');
  p_from2 := replace(p_from2, chr(13), ''); p_to2 := replace(p_to2, chr(13), '');
  if position(p_to in v) > 0 then return; end if;              -- already done
  if position(p_from in v) = 0 then raise exception 'SQL 72: part not found in %: %', p_function, p_from; end if;
  v := replace(v, p_from, p_to);
  if p_from2 is not null then
    if position(p_from2 in v) = 0 then raise exception 'SQL 72: part not found in %: %', p_function, p_from2; end if;
    v := replace(v, p_from2, p_to2);
  end if;
  execute v;
end;
$$;

alter table public.deliveries
  add column if not exists goods_payment text check (goods_payment in ('send_first', 'pay_back')),
  add column if not exists goods_amount_gmd numeric check (goods_amount_gmd > 0);

insert into public.app_settings (key, value) values ('goods_max_gmd', '1000'::jsonb) on conflict (key) do nothing;
create or replace function public.spectrum_goods_max()
returns numeric language sql stable security definer set search_path = '' as $$
  select coalesce((select (a.value #>> '{}')::numeric from public.app_settings a where a.key = 'goods_max_gmd'), 1000);
$$;

-- What the booking says about it, checked. Null = nothing to pay at the shop.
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
  return p->>'goods_payment';
end;
$$;

select pg_temp.patch('public.create_delivery(jsonb)',
$a$    scheduled_for
  ) values ($a$,
$b$    scheduled_for, goods_payment, goods_amount_gmd
  ) values ($b$,
$a$    (p->>'scheduled_for')::timestamptz
  )
  returning$a$,
$b$    (p->>'scheduled_for')::timestamptz,
    public.spectrum_goods(p), case when public.spectrum_goods(p) is not null then round((p->>'goods_amount_gmd')::numeric) end
  )
  returning$b$);

-- Seen by the customer, the rider with the delivery, and Dispatch …
select pg_temp.patch('public.spectrum_stop_json(public.deliveries, boolean)',
  E'''handover_name'', d.handover_name, ''handover_relationship'', d.handover_relationship) end;',
  E'''handover_name'', d.handover_name, ''handover_relationship'', d.handover_relationship,\n      ''goods_payment'', d.goods_payment, ''goods_amount_gmd'', d.goods_amount_gmd) end;');
-- … and by the rider before he accepts, in the app and in the notification.
select pg_temp.patch('public.spectrum_rider_state(uuid)',
  E'''payment_status'', d.payment_status,\n      ''distance_km'', o.distance_km',
  E'''payment_status'', d.payment_status,\n      ''goods_payment'', d.goods_payment, ''goods_amount_gmd'', d.goods_amount_gmd,\n      ''distance_km'', o.distance_km');
select pg_temp.patch('public.spectrum_push_offer()',
  E'|| '' · answer within 2 minutes''',
  E'|| case when d.goods_payment is not null then '' · pay D'' || round(d.goods_amount_gmd)::text || '' at the shop'' else '''' end\n'
  || E'        || '' · answer within 2 minutes''');

-- The rider is at the shop and may have paid already: the customer can no longer cancel with one tap.
select pg_temp.patch('public.customer_cancel_delivery(uuid, text)',
  E'Please contact SmileYobu Dispatch\';\n  end if;\n  update public.delivery_offers',
  E'Please contact SmileYobu Dispatch\';\n  end if;\n  if v_d.goods_payment = \'pay_back\' and v_d.arrived_pickup_at is not null then\n'
  || E'    raise exception \'The rider is already at the shop and may have paid for you. Please call the rider or SmileYobu\';\n  end if;\n  update public.delivery_offers');

-- A rider without enough money may say no: it does not count for his acceptance rate.
create or replace function public.spectrum_goods_decline()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if position('I cannot pay the shop' in coalesce(new.rejection_reason, '')) > 0 and exists (
       select 1 from public.deliveries d where d.id = new.delivery_id and d.goods_payment is not null) then
    new.counts := false;
  end if;
  return new;
end;
$$;
drop trigger if exists delivery_offers_goods on public.delivery_offers;
create trigger delivery_offers_goods before update of status on public.delivery_offers
  for each row when (new.status = 'rejected') execute function public.spectrum_goods_decline();

insert into public.spectrum_texts (en, fr, ar, pattern) values
  ('pay D{} at the shop', 'payer D{} au magasin', 'ادفع D{} في المتجر', '^pay D(.+?) at the shop$')
on conflict (en) do update set fr = excluded.fr, ar = excluded.ar, pattern = excluded.pattern;

revoke all on function public.spectrum_goods_max() from public, anon, authenticated;
revoke all on function public.spectrum_goods(jsonb) from public, anon, authenticated;
revoke all on function public.spectrum_goods_decline() from public, anon, authenticated;

commit;

notify pgrst, 'reload schema';

-- Check: expect 2 x OK.
select 'Booking takes the price of the goods' as "check", case when pg_get_functiondef('public.create_delivery(jsonb)'::regprocedure) like '%spectrum_goods(p)%'
  then 'OK' else 'PROBLEM' end as result
union all select 'Rider sees it before accepting', case when pg_get_functiondef('public.spectrum_rider_state(uuid)'::regprocedure) like '%goods_amount_gmd%'
  and pg_get_functiondef('public.spectrum_push_offer()'::regprocedure) like '%at the shop%'
  and pg_get_functiondef('public.spectrum_stop_json(public.deliveries, boolean)'::regprocedure) like '%goods_payment%' then 'OK' else 'PROBLEM' end;
