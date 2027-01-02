-- SmileYobu · SQL 044: riders on their own motorbike get 85% of each delivery charge (SmileYobu keeps 15%).
-- Riders on a SmileYobu motorbike stay at 30% (SmileYobu provides the motorbike, fuel and maintenance).
-- Owner's decision, 24 Dec 2026. Run once in the SQL Editor. Safe to run again.

begin;

create or replace function public.admin_assign_motorbike(p_motorbike uuid, p_rider uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := public.spectrum_require_admin();
  m public.motorbikes;
begin
  select * into m from public.motorbikes where id = p_motorbike;
  if not found then raise exception 'Motorbike not found'; end if;
  update public.riders set motorbike_id = null, vehicle_plate = null, vehicle_model = null, vehicle_colour = null
   where motorbike_id = p_motorbike;
  if p_rider is not null then
    update public.riders set motorbike_id = m.id, vehicle_plate = m.plate, vehicle_model = m.model, vehicle_colour = m.colour,
           own_motorbike = m.owned_by_rider, rider_share = case when m.owned_by_rider then 0.85 else 0.30 end
     where user_id = p_rider;
  end if;
  return jsonb_build_object('ok', true, 'message', case when p_rider is null then 'Motorbike taken back' else 'Motorbike assigned' end);
end;
$$;
grant execute on function public.admin_assign_motorbike(uuid, uuid) to authenticated;

-- Riders who already have their own motorbike move from 80% to 85%.
-- (Earnings are worked out from the current share, so this also applies to deliveries not yet paid out –
--  fine during the pilot, where no real payouts have been made.)
update public.riders set rider_share = 0.85 where own_motorbike = true and rider_share = 0.80;

commit;

-- Check: riders and their share.
select own_motorbike, rider_share, count(*) from public.riders group by 1, 2 order by 1;
