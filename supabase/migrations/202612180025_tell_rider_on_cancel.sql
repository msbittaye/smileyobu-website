-- SmileYobu · SQL 025: tell the rider straight away when a delivery they are working on is cancelled
-- (by the customer or by Dispatch). Push notification "Delivery cancelled – don't go to the pickup".
-- Safe to run again.

begin;

create or replace function public.spectrum_tell_rider_cancelled()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_rider uuid;
  v_who text;
begin
  if new.status = 'cancelled' and old.status is distinct from 'cancelled'
     and old.status in ('assigned', 'heading_to_pickup', 'collected', 'on_the_way') then
    select o.rider_id into v_rider
      from public.delivery_offers o
     where o.delivery_id = new.id and o.status in ('accepted', 'released')
     order by o.offered_at desc limit 1;
    -- The rider who cancelled it themselves (sender no-show) does not need telling.
    if v_rider is null or v_rider = auth.uid() then return null; end if;
    v_who := case when auth.uid() = new.customer_id then 'The customer cancelled'
                  else 'SmileYobu Dispatch cancelled' end;
    perform public.spectrum_push(v_rider, 'Delivery cancelled',
      format('%s %s. Do not go to the pickup – you are free for a new delivery.', v_who, new.reference),
      jsonb_build_object('kind', 'rider', 'delivery_id', new.id));
  end if;
  return null;
exception when others then
  return null; -- never block a cancellation because a notification failed
end;
$$;

drop trigger if exists deliveries_tell_rider_cancelled on public.deliveries;
create trigger deliveries_tell_rider_cancelled
  after update of status on public.deliveries
  for each row execute function public.spectrum_tell_rider_cancelled();

commit;

select 'Tell-rider-on-cancel rule (expect 1)' as item, count(*)::text as result
  from pg_trigger where tgname = 'deliveries_tell_rider_cancelled';
