-- SmileYobu pilot · Rider application: guarantor relationship, bank name and BBAN.
-- Run once in the Supabase SQL Editor (Spectrum Delivery Dev). Safe to run again.
-- Adds three columns and updates two functions. Nothing is deleted.

begin;

alter table public.rider_applications
  add column if not exists guarantor_relationship text,
  add column if not exists payout_bank text,
  add column if not exists payout_bban text;

create or replace function public.save_rider_application(p jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_status text;
begin
  if auth.uid() is null then raise exception 'Please sign in'; end if;
  insert into public.rider_applications (user_id) values (auth.uid()) on conflict (user_id) do nothing;
  select status into v_status from public.rider_applications where user_id = auth.uid();
  if v_status not in ('draft', 'changes_requested') then
    raise exception 'This application can no longer be changed';
  end if;
  update public.rider_applications set
    first_name = nullif(btrim(p->>'first_name'), ''), surname = nullif(btrim(p->>'surname'), ''),
    date_of_birth = nullif(p->>'date_of_birth', '')::date, phone = nullif(btrim(p->>'phone'), ''),
    address = nullif(btrim(p->>'address'), ''), face_photo_path = nullif(p->>'face_photo_path', ''),
    id_type = nullif(p->>'id_type', ''), id_type_other = nullif(btrim(p->>'id_type_other'), ''),
    id_number = nullif(btrim(p->>'id_number'), ''), id_expiry = nullif(p->>'id_expiry', '')::date,
    id_front_path = nullif(p->>'id_front_path', ''), id_back_path = nullif(p->>'id_back_path', ''),
    licence_number = nullif(btrim(p->>'licence_number'), ''), licence_category = nullif(btrim(p->>'licence_category'), ''),
    licence_expiry = nullif(p->>'licence_expiry', '')::date, licence_photo_path = nullif(p->>'licence_photo_path', ''),
    licence_valid_confirmed = coalesce((p->>'licence_valid_confirmed')::boolean, false),
    emergency_name = nullif(btrim(p->>'emergency_name'), ''), emergency_relationship = nullif(btrim(p->>'emergency_relationship'), ''),
    emergency_phone = nullif(btrim(p->>'emergency_phone'), ''),
    guarantor_name = nullif(btrim(p->>'guarantor_name'), ''), guarantor_phone = nullif(btrim(p->>'guarantor_phone'), ''),
    guarantor_address = nullif(btrim(p->>'guarantor_address'), ''),
    guarantor_relationship = nullif(btrim(p->>'guarantor_relationship'), ''),
    payout_bank = nullif(btrim(p->>'payout_bank'), ''), payout_bban = nullif(btrim(p->>'payout_bban'), ''),
    payout_method = nullif(p->>'payout_method', ''), payout_name = nullif(btrim(p->>'payout_name'), ''),
    payout_number = nullif(btrim(p->>'payout_number'), ''),
    own_motorbike = coalesce((p->>'own_motorbike')::boolean, false),
    bike_plate = nullif(upper(btrim(p->>'bike_plate')), ''), bike_model = nullif(btrim(p->>'bike_model'), ''),
    bike_colour = nullif(btrim(p->>'bike_colour'), ''), bike_photo_path = nullif(p->>'bike_photo_path', ''),
    bike_insurance_expiry = nullif(p->>'bike_insurance_expiry', '')::date,
    bike_insurance_photo_path = nullif(p->>'bike_insurance_photo_path', ''),
    bike_road_licence_expiry = nullif(p->>'bike_road_licence_expiry', '')::date,
    terms_accepted = coalesce((p->>'terms_accepted')::boolean, false),
    updated_at = now()
  where user_id = auth.uid();
  return public.my_rider_application();
end;
$$;

create or replace function public.submit_rider_application()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  a public.rider_applications;
  v_missing text[] := '{}';
begin
  select * into a from public.rider_applications where user_id = auth.uid();
  if not found then raise exception 'Please fill in the form first'; end if;
  if a.status not in ('draft', 'changes_requested') then raise exception 'This application has already been sent'; end if;
  if a.first_name is null or a.surname is null then v_missing := v_missing || 'name'::text; end if;
  if a.date_of_birth is null then v_missing := v_missing || 'date of birth'::text;
  elsif a.date_of_birth > current_date - interval '18 years' then raise exception 'You must be at least 18 years old to apply'; end if;
  if a.phone is null or a.address is null then v_missing := v_missing || 'phone and address'::text; end if;
  if a.face_photo_path is null then v_missing := v_missing || 'photo of yourself'::text; end if;
  if a.id_type is null or a.id_number is null or a.id_front_path is null then v_missing := v_missing || 'identity document'::text; end if;
  if a.id_type = 'Other' and a.id_type_other is null then v_missing := v_missing || 'name of the identity document'::text; end if;
  if a.licence_number is null or a.licence_expiry is null or a.licence_photo_path is null then v_missing := v_missing || 'driving licence'::text; end if;
  if a.licence_expiry is not null and a.licence_expiry < current_date then raise exception 'Your driving licence has expired'; end if;
  if not a.licence_valid_confirmed then v_missing := v_missing || 'confirmation that your licence is valid'::text; end if;
  if a.emergency_name is null or a.emergency_phone is null then v_missing := v_missing || 'emergency contact'::text; end if;
  if a.payout_method is null or a.payout_number is null then v_missing := v_missing || 'where to pay your earnings'::text; end if;
  if a.payout_method = 'Bank account' and (a.payout_bank is null or a.payout_bban is null or a.payout_name is null) then
    v_missing := v_missing || 'bank, BBAN and account holder name'::text;
  end if;
  if a.own_motorbike and (a.bike_plate is null or a.bike_photo_path is null or a.bike_insurance_expiry is null) then
    v_missing := v_missing || 'motorbike details'::text;
  end if;
  if not a.terms_accepted then v_missing := v_missing || 'agreement to the rider terms'::text; end if;
  if array_length(v_missing, 1) > 0 then
    raise exception 'Still missing: %', array_to_string(v_missing, ', ');
  end if;
  update public.rider_applications
     set status = 'submitted', submitted_at = now(), review_note = null, updated_at = now()
   where id = a.id;
  return public.my_rider_application();
end;
$$;

-- Also refuse to save a date of birth under 18 (not only when sending).
create or replace function public.spectrum_check_applicant_age()
returns trigger language plpgsql set search_path = '' as $$
begin
  if new.date_of_birth is not null and new.date_of_birth > current_date - interval '18 years' then
    raise exception 'You must be at least 18 years old to apply';
  end if;
  return new;
end;
$$;
do $$
begin
  if not exists (select 1 from pg_trigger where tgname = 'rider_applications_age'
                  and tgrelid = 'public.rider_applications'::regclass) then
    create trigger rider_applications_age before insert or update of date_of_birth on public.rider_applications
      for each row execute function public.spectrum_check_applicant_age();
  end if;
end $$;

revoke all on function public.save_rider_application(jsonb) from public, anon;
revoke all on function public.submit_rider_application() from public, anon;
grant execute on function public.save_rider_application(jsonb) to authenticated;
grant execute on function public.submit_rider_application() to authenticated;

commit;

-- Check: expect 3 new columns.
select 'New application columns (expect 3)' as item, count(*)::text as result
  from information_schema.columns
 where table_schema = 'public' and table_name = 'rider_applications'
   and column_name in ('guarantor_relationship', 'payout_bank', 'payout_bban');
