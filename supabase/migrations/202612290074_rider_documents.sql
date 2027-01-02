-- SmileYobu SQL 74 (29 Dec 2026). Needs SQL 73. Safe to run again.
-- Riders send a new photo, licence, insurance …; Dispatch checks them or uploads for the rider. Reminders 30, 14 and
-- 7 days before a document expires and on the day; then suspended until the new one is approved. "Bicycles" that are too fast.
begin;

create or replace function pg_temp.patch(p_function regprocedure, p_from text, p_to text)
returns void language plpgsql as $$
declare v text := replace(pg_get_functiondef(p_function), chr(13), '');
begin
  p_from := replace(p_from, chr(13), ''); p_to := replace(p_to, chr(13), '');
  if position(p_to in v) > 0 then return; end if;              -- already done
  if position(p_from in v) = 0 then raise exception 'SQL 74: part not found in %: %', p_function, p_from; end if;
  execute replace(v, p_from, p_to);
end;
$$;

create table if not exists public.rider_documents (
  id uuid primary key default gen_random_uuid(),
  rider_id uuid not null references public.riders(user_id) on delete cascade,
  kind text not null check (kind in ('photo', 'licence', 'insurance', 'road_licence', 'id_card', 'work_permit')),
  photo_path text not null,
  expiry date,
  old_photo text,                  -- what was valid before (kept as history)
  old_expiry date,
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'replaced')),
  note text,
  uploaded_by uuid,
  decided_by uuid,
  created_at timestamptz not null default now(),
  decided_at timestamptz
);
create index if not exists rider_documents_rider on public.rider_documents (rider_id, kind, created_at desc);
create table if not exists public.document_reminders (
  about uuid not null,             -- the rider, or a SmileYobu motorbike
  kind text not null,
  expiry date not null,
  stage int not null,
  sent_at timestamptz not null default now(),
  primary key (about, kind, expiry, stage)
);
alter table public.rider_documents enable row level security;      -- only through the functions below
alter table public.document_reminders enable row level security;
revoke all on public.rider_documents, public.document_reminders from anon, authenticated;

-- Dispatch may put a photo into the folder of a rider.
drop policy if exists "rider docs: staff upload for a rider" on storage.objects;
create policy "rider docs: staff upload for a rider" on storage.objects for insert to authenticated
  with check (bucket_id in ('rider-documents', 'rider-photos')
    and exists (select 1 from public.user_roles ur where ur.user_id = auth.uid() and ur.role in ('dispatcher', 'admin'))
    and exists (select 1 from public.riders r where r.user_id::text = (storage.foldername(name))[1]));

create or replace function public.spectrum_document_name(p_kind text)
returns text language sql immutable set search_path = '' as $$
  select case p_kind when 'photo' then 'profile photo' when 'licence' then 'driving licence' when 'insurance' then 'motorbike insurance'
    when 'road_licence' then 'road licence' when 'id_card' then 'identity document' when 'work_permit' then 'work permit' end;
$$;

-- What this rider needs now. blocks: no riding when it has expired. mine: the rider sends it (not for a SmileYobu motorbike).
create or replace function public.spectrum_rider_papers(p_rider uuid)
returns table (kind text, expiry date, photo text, blocks boolean, mine boolean)
language sql stable security definer set search_path = '' as $$
  with r as (select x.*, m.insurance_expiry, m.road_licence_expiry, m.owned_by_rider
               from public.riders x left join public.motorbikes m on m.id = x.motorbike_id where x.user_id = p_rider),
  a as (select * from public.rider_applications x where x.user_id = p_rider order by (x.status = 'approved') desc, x.created_at desc limit 1),
  -- The newest approved photo of each document, wherever it came from.
  p as (select distinct on (z.kind) z.kind, z.path from (
      select d.kind, d.photo_path as path, d.decided_at as at from public.rider_documents d where d.rider_id = p_rider and d.status = 'approved'
      union all select 'licence', q.licence_photo_path, q.decided_at from public.rider_vehicle_requests q where q.rider_id = p_rider and q.status = 'approved'
      union all select 'insurance', q.insurance_photo_path, q.decided_at from public.rider_vehicle_requests q where q.rider_id = p_rider and q.status = 'approved' and q.kind = 'own_motorbike'
      union all select 'licence', a.licence_photo_path, a.created_at from a union all select 'insurance', a.bike_insurance_photo_path, a.created_at from a
      union all select 'id_card', a.id_front_path, a.created_at from a union all select 'work_permit', a.work_permit_path, a.created_at from a
    ) z where coalesce(z.path, '') <> '' order by z.kind, z.at desc nulls last)
  select k.kind, k.expiry, case when k.kind = 'photo' then r.photo_url else p.path end, k.blocks, k.mine
    from r left join a on true
    cross join lateral (values
      (1, 'photo', null::date, false, true, true),
      (2, 'licence', r.licence_expiry, true, true, r.vehicle <> 'bicycle'),
      (3, 'insurance', r.insurance_expiry, true, coalesce(r.owned_by_rider, false), r.vehicle <> 'bicycle' and r.motorbike_id is not null),
      (4, 'road_licence', r.road_licence_expiry, true, coalesce(r.owned_by_rider, false), r.vehicle <> 'bicycle' and r.motorbike_id is not null),
      (5, 'id_card', a.id_expiry, false, true, a.id is not null),
      (6, 'work_permit', a.work_permit_expiry, true, true, a.work_permit_expiry is not null)
    ) k(ord, kind, expiry, blocks, mine, needed)
    left join p on p.kind = k.kind
   where k.needed order by k.ord;
$$;

create or replace function public.spectrum_papers_ok(p_rider uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select not exists (select 1 from public.spectrum_rider_papers(p_rider) x where x.blocks and x.expiry < current_date);
$$;

create or replace function public.spectrum_papers_json(p_rider uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('rider_id', r.user_id, 'name', r.display_name, 'vehicle', r.vehicle,
      'suspended', r.suspended_at is not null, 'suspend_reason', r.suspend_reason,
      'documents', coalesce((select jsonb_agg(jsonb_build_object('kind', x.kind, 'expiry', x.expiry, 'days', x.expiry - current_date,
            'photo', x.photo, 'blocks', x.blocks, 'mine', x.mine,
            'request', (select jsonb_build_object('id', d.id, 'status', d.status, 'photo', d.photo_path, 'expiry', d.expiry, 'note', d.note, 'at', d.created_at)
                          from public.rider_documents d where d.rider_id = r.user_id and d.kind = x.kind and d.status <> 'replaced'
                         order by d.created_at desc limit 1)))
          from public.spectrum_rider_papers(r.user_id) x), '[]'::jsonb))
    from public.riders r where r.user_id = p_rider;
$$;

-- Also for a suspended rider: he must be able to send the new document.
create or replace function public.rider_documents_list()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.riders r where r.user_id = auth.uid() and r.approved_at is not null and r.left_at is null) then
    raise exception 'This is only for riders';
  end if;
  return public.spectrum_papers_json(auth.uid());
end;
$$;

create or replace function public.spectrum_add_document(p_rider uuid, p_kind text, p_path text, p_expiry date, p_by uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare x record; v_id uuid;
begin
  select * into x from public.spectrum_rider_papers(p_rider) y where y.kind = p_kind;
  if not found then raise exception 'This document is not needed'; end if;
  if not x.mine then raise exception 'SmileYobu takes care of this document'; end if;
  if coalesce(p_path, '') !~ ('^' || p_rider::text || '/[A-Za-z0-9_.-]+$') then raise exception 'Please add a photo'; end if;
  if p_kind = 'photo' then p_expiry := null;
  elsif p_expiry is null then raise exception 'Please choose the new expiry date';
  elsif p_expiry <= current_date then raise exception 'This document has already expired';
  elsif p_expiry > current_date + 7400 then raise exception 'Please check the expiry date';
  end if;
  update public.rider_documents set status = 'replaced', decided_at = now() where rider_id = p_rider and kind = p_kind and status = 'pending';
  insert into public.rider_documents (rider_id, kind, photo_path, expiry, old_photo, old_expiry, uploaded_by)
  values (p_rider, p_kind, p_path, p_expiry, x.photo, x.expiry, p_by) returning id into v_id;
  return v_id;
end;
$$;

create or replace function public.rider_send_document(p_kind text, p_path text, p_expiry date)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r public.riders;
begin
  select * into r from public.riders where user_id = auth.uid() and approved_at is not null and left_at is null;
  if not found then raise exception 'This is only for riders'; end if;
  if (select count(*) from public.rider_documents d where d.rider_id = r.user_id and d.created_at > now() - interval '1 day') >= 15 then
    raise exception 'Too many changes today. Please contact SmileYobu';
  end if;
  perform public.spectrum_add_document(r.user_id, p_kind, p_path, p_expiry, r.user_id);
  perform public.spectrum_tell_staff('rider_document', 'A rider sent a new document',
    format('%s: %s. Please check it.', coalesce(nullif(btrim(r.display_name), ''), 'A rider'), public.spectrum_document_name(p_kind)));
  return public.spectrum_papers_json(r.user_id);
end;
$$;

create or replace function public.dispatch_decide_document(p_id uuid, p_approve boolean, p_note text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := public.spectrum_require_dispatch();
  d public.rider_documents;
  r public.riders;
  v_free boolean := false;
  s record;
begin
  select * into d from public.rider_documents where id = p_id for update;
  if not found or d.status <> 'pending' then raise exception 'This request is already closed'; end if;
  if d.rider_id = v_uid then raise exception 'You cannot check your own documents'; end if;
  if not coalesce(p_approve, false) then
    if coalesce(btrim(p_note), '') = '' then raise exception 'Please write a short note for the rider'; end if;
    update public.rider_documents set status = 'rejected', note = left(btrim(p_note), 300), decided_by = v_uid, decided_at = now() where id = d.id;
    perform public.spectrum_push(d.rider_id, 'Your documents', 'A document was not accepted. Tap to see why.', jsonb_build_object('kind', 'documents'));
    return jsonb_build_object('ok', true, 'message', 'Rejected. The old one stays valid until it expires');
  end if;
  if d.expiry <= current_date then raise exception 'This document has already expired'; end if;
  select * into r from public.riders where user_id = d.rider_id for update;
  if d.kind = 'photo' then
    update public.riders set photo_url = 'https://bvktrpyefynrjqrabxas.supabase.co/storage/v1/object/public/rider-photos/' || d.photo_path where user_id = r.user_id;
  elsif d.kind = 'licence' then update public.riders set licence_expiry = d.expiry where user_id = r.user_id;
  elsif d.kind in ('insurance', 'road_licence') then
    update public.motorbikes m set insurance_expiry = case when d.kind = 'insurance' then d.expiry else m.insurance_expiry end,
           road_licence_expiry = case when d.kind = 'road_licence' then d.expiry else m.road_licence_expiry end, updated_at = now()
     where m.id = r.motorbike_id and m.owned_by_rider;
    if not found then raise exception 'This rider has no own motorbike now'; end if;
  else
    update public.rider_applications a set id_expiry = case when d.kind = 'id_card' then d.expiry else a.id_expiry end,
           work_permit_expiry = case when d.kind = 'work_permit' then d.expiry else a.work_permit_expiry end
     where a.user_id = r.user_id;
  end if;
  update public.rider_documents set status = 'approved', note = nullif(btrim(p_note), ''), decided_by = v_uid, decided_at = now() where id = d.id;

  -- Suspended only because of the document: active again.
  if r.suspended_at is not null and r.left_at is null and r.suspend_reason like 'Documents expired:%' and public.spectrum_papers_ok(r.user_id) then
    update public.riders set suspended_at = null, suspend_reason = null where user_id = r.user_id;
    v_free := true;
  end if;
  if d.uploaded_by is not distinct from d.rider_id or v_free then
    perform public.spectrum_push(d.rider_id, 'Your documents', case when v_free
      then 'Your new document was approved. You can go online again.' else 'Your new document was approved.' end, jsonb_build_object('kind', 'documents'));
  end if;
  -- One person of Dispatch may do it alone; the admins hear about it.
  if not exists (select 1 from public.user_roles ur where ur.user_id = v_uid and ur.role = 'admin') then
    for s in select ur.user_id from public.user_roles ur where ur.role = 'admin' loop
      perform public.spectrum_push(s.user_id, 'Dispatch approved a document', format('%s: %s%s. By %s.', r.display_name, public.spectrum_document_name(d.kind),
        coalesce(', valid until ' || to_char(d.expiry, 'DD/MM/YYYY'), ''), coalesce((select p.full_name from public.profiles p where p.id = v_uid), 'Dispatch')),
        jsonb_build_object('kind', 'rider_document'));
    end loop;
  end if;
  return jsonb_build_object('ok', true, 'message', case when v_free then 'Approved. The rider is active again' else 'Approved' end);
end;
$$;

-- Dispatch has the paper in the hand: photo and approval in one step.
create or replace function public.dispatch_send_document(p_rider uuid, p_kind text, p_path text, p_expiry date)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := public.spectrum_require_dispatch();
begin
  if p_rider = v_uid then raise exception 'You cannot check your own documents'; end if;
  return public.dispatch_decide_document(public.spectrum_add_document(p_rider, p_kind, p_path, p_expiry, v_uid), true, null);
end;
$$;

create or replace function public.dispatch_rider_documents(p_rider uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.spectrum_require_dispatch();
  return public.spectrum_papers_json(p_rider) || jsonb_build_object('history', coalesce((select jsonb_agg(h.j order by h.at desc) from (
    select coalesce(d.decided_at, d.created_at) as at, jsonb_build_object('kind', d.kind, 'status', d.status, 'expiry', d.expiry, 'old_expiry', d.old_expiry,
        'photo', d.photo_path, 'old_photo', d.old_photo, 'note', d.note, 'at', coalesce(d.decided_at, d.created_at),
        'uploaded_by', (select p.full_name from public.profiles p where p.id = d.uploaded_by),
        'decided_by', (select p.full_name from public.profiles p where p.id = d.decided_by)) as j
      from public.rider_documents d where d.rider_id = p_rider and d.status <> 'pending' order by 1 desc limit 30) h), '[]'::jsonb));
end;
$$;

create or replace function public.dispatch_documents()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.spectrum_require_dispatch();
  return jsonb_build_object(
    'pending', coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'rider_id', d.rider_id, 'name', r.display_name, 'kind', d.kind,
          'photo', d.photo_path, 'expiry', d.expiry, 'old_photo', d.old_photo, 'old_expiry', d.old_expiry, 'at', d.created_at) order by d.created_at)
        from public.rider_documents d join public.riders r on r.user_id = d.rider_id where d.status = 'pending'), '[]'::jsonb),
    'expiring', coalesce((select jsonb_agg(z.j order by z.expiry) from (
        select x.expiry, jsonb_build_object('rider_id', r.user_id, 'name', r.display_name, 'kind', x.kind, 'expiry', x.expiry, 'days', x.expiry - current_date,
               'mine', x.mine, 'plate', case when not x.mine then r.vehicle_plate end) as j
          from public.riders r cross join lateral public.spectrum_rider_papers(r.user_id) x
         where r.approved_at is not null and r.left_at is null and x.expiry <= current_date + 30) z), '[]'::jsonb));
end;
$$;

-- Every hour from 7 to 20: reminders and suspension.
create or replace function public.spectrum_documents_tick(p_now timestamptz default now())
returns void language plpgsql security definer set search_path = '' as $$
declare x record; v_days int; v_stage int; v_new int; v_title text;
begin
  if extract(hour from p_now at time zone 'Africa/Banjul') not between 7 and 20 then return; end if;
  for x in select r.user_id, r.display_name, r.suspended_at, y.* from public.riders r cross join lateral public.spectrum_rider_papers(r.user_id) y
            where r.approved_at is not null and r.left_at is null and y.mine and y.expiry <= current_date + 30 loop
    v_days := x.expiry - current_date;
    v_title := 'Your ' || public.spectrum_document_name(x.kind);
    if v_days < 0 and x.blocks then
      if x.suspended_at is null and not public.spectrum_rider_busy(x.user_id) then       -- a delivery is finished first
        perform public.spectrum_rider_off(x.user_id, 'Documents expired');
        update public.riders set suspended_at = now(), suspend_reason = 'Documents expired: ' || public.spectrum_document_name(x.kind)
         where user_id = x.user_id and suspended_at is null;
        if found then
          perform public.spectrum_push(x.user_id, v_title, 'It has expired. You get no more offers until you send the new one.', jsonb_build_object('kind', 'documents'));
          perform public.spectrum_tell_staff('rider_document', 'A rider is suspended: document expired',
            format('%s: %s, expired on %s.', coalesce(x.display_name, 'Rider'), public.spectrum_document_name(x.kind), to_char(x.expiry, 'DD/MM/YYYY')));
        end if;
      end if;
      continue;
    end if;
    v_stage := case when v_days <= 0 then 0 when v_days <= 7 then 7 when v_days <= 14 then 14 else 30 end;
    if exists (select 1 from public.rider_documents d where d.rider_id = x.user_id and d.kind = x.kind and d.status = 'pending') then continue; end if;
    insert into public.document_reminders (about, kind, expiry, stage) values (x.user_id, x.kind, x.expiry, v_stage) on conflict do nothing;
    get diagnostics v_new = row_count;
    if v_new > 0 then
      perform public.spectrum_push(x.user_id, v_title, case
        when v_days < 0 then 'It has expired. Please send the new one: Profile, My documents.'
        when v_days = 0 and x.blocks then 'It expires today. Send the new one now, or you cannot ride tomorrow.'
        when v_days = 0 then 'It expires today. Please send the new one: Profile, My documents.'
        else format('It expires on %s. Please send the new one: Profile, My documents.', to_char(x.expiry, 'DD/MM/YYYY')) end,
        jsonb_build_object('kind', 'documents'));
    end if;
  end loop;

  -- SmileYobu's own motorbikes: Dispatch is reminded.
  for x in select m.id, m.plate, k.kind, k.expiry from public.motorbikes m
             cross join lateral (values ('insurance', m.insurance_expiry), ('road_licence', m.road_licence_expiry)) k(kind, expiry)
            where m.active and not coalesce(m.owned_by_rider, false) and k.expiry <= current_date + 30 loop
    v_days := x.expiry - current_date;
    v_stage := case when v_days < 0 then -1 when v_days = 0 then 0 when v_days <= 7 then 7 when v_days <= 14 then 14 else 30 end;
    insert into public.document_reminders (about, kind, expiry, stage) values (x.id, x.kind, x.expiry, v_stage) on conflict do nothing;
    get diagnostics v_new = row_count;
    if v_new > 0 then
      perform public.spectrum_tell_staff('rider_document', format('Motorbike %s: %s', x.plate, public.spectrum_document_name(x.kind)),
        case when v_days < 0 then 'It has expired. Nobody can ride with this motorbike.' else format('It expires on %s.', to_char(x.expiry, 'DD/MM/YYYY')) end);
    end if;
  end loop;
end;
$$;

-- No new offers from the first minute after the expiry date.
select pg_temp.patch('public.spectrum_dispatch_tick()',
  E'           and rd.suspended_at is null\n           and rd.last_lat is not null',
  E'           and rd.suspended_at is null\n           and public.spectrum_papers_ok(rd.user_id)\n           and rd.last_lat is not null');
select pg_temp.patch('public.dispatch_inbox_counts()',
  E'    ''reports'', (select',
  E'    ''documents'', (select count(*) from public.rider_documents where status = ''pending''),\n    ''reports'', (select');

-- "Bicycle" as fast as a motorbike: average of 2 minutes or more, straight line, so one wrong GPS point does not matter.
alter table public.riders add column if not exists pace_lat double precision, add column if not exists pace_lng double precision,
  add column if not exists pace_at timestamptz, add column if not exists pace_told_at timestamptz;
create or replace function public.spectrum_bicycle_pace()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_s numeric; v_kmh numeric;
begin
  if new.vehicle is distinct from 'bicycle' or not new.is_online or new.last_lat is null then new.pace_at := null; return new; end if;
  v_s := extract(epoch from (now() - new.pace_at));
  if v_s is not null and v_s < 120 then return new; end if;
  if v_s <= 600 then
    v_kmh := public.spectrum_km(new.pace_lat, new.pace_lng, new.last_lat, new.last_lng) / v_s * 3600;
    if v_kmh > public.spectrum_offer_rule('bicycle_max_kmh', 35) and v_kmh < 130
       and (new.pace_told_at is null or new.pace_told_at < now() - interval '12 hours') then
      new.pace_told_at := now();
      perform public.spectrum_tell_staff('bicycle_speed', 'A bicycle is very fast',
        format('%s rides with a bicycle but moved at about %s km/h. Please check if it is a motorbike.', coalesce(new.display_name, 'A rider'), round(v_kmh)));
    end if;
  end if;
  new.pace_lat := new.last_lat; new.pace_lng := new.last_lng; new.pace_at := now();
  return new;
exception when others then return new;   -- must never stop the position
end;
$$;
drop trigger if exists riders_bicycle_pace on public.riders;
create trigger riders_bicycle_pace before update of last_lat, last_lng on public.riders for each row execute function public.spectrum_bicycle_pace();

insert into public.spectrum_texts (en, fr, ar, pattern) values
  ('Your driving licence', 'Votre permis de conduire', 'رخصة قيادتك', null),
  ('Your motorbike insurance', 'L''assurance de votre moto', 'تأمين دراجتك النارية', null),
  ('Your road licence', 'Votre vignette', 'رخصة سير دراجتك', null),
  ('Your identity document', 'Votre pièce d''identité', 'وثيقة هويتك', null),
  ('Your work permit', 'Votre permis de travail', 'تصريح عملك', null),
  ('Your documents', 'Vos documents', 'مستنداتك', null),
  ('It expires on {}.', 'Il expire le {}.', 'تنتهي صلاحيتها في {}.', '^It expires on (.+?)\.$'),
  ('It expires today.', 'Il expire aujourd''hui.', 'تنتهي صلاحيتها اليوم.', null),
  ('It has expired.', 'Il a expiré.', 'انتهت صلاحيتها.', null),
  ('Please send the new one: Profile, My documents.', 'Veuillez envoyer le nouveau : Profil, Mes documents.', 'يرجى إرسال الجديدة: الملف الشخصي، مستنداتي.', null),
  ('Send the new one now, or you cannot ride tomorrow.', 'Envoyez le nouveau maintenant, sinon vous ne pourrez pas rouler demain.', 'أرسل الجديدة الآن، وإلا فلن تتمكن من العمل غدًا.', null),
  ('You get no more offers until you send the new one.', 'Vous ne recevez plus d''offres tant que vous n''envoyez pas le nouveau.', 'لن تصلك عروض حتى ترسل الجديدة.', null),
  ('A document was not accepted.', 'Un document n''a pas été accepté.', 'لم يُقبل أحد المستندات.', null),
  ('Your new document was approved.', 'Votre nouveau document a été approuvé.', 'تمت الموافقة على مستندك الجديد.', null),
  ('You can go online again.', 'Vous pouvez de nouveau vous mettre en ligne.', 'يمكنك الاتصال من جديد.', null)
on conflict (en) do update set fr = excluded.fr, ar = excluded.ar, pattern = excluded.pattern;

do $$
declare f text;
begin
  foreach f in array array['spectrum_document_name(text)', 'spectrum_rider_papers(uuid)', 'spectrum_papers_ok(uuid)', 'spectrum_papers_json(uuid)',
      'spectrum_add_document(uuid,text,text,date,uuid)', 'spectrum_documents_tick(timestamptz)', 'spectrum_bicycle_pace()'] loop
    execute 'revoke all on function public.' || f || ' from public, anon, authenticated';
  end loop;
  foreach f in array array['rider_documents_list()', 'rider_send_document(text,text,date)', 'dispatch_decide_document(uuid,boolean,text)',
      'dispatch_send_document(uuid,text,text,date)', 'dispatch_rider_documents(uuid)', 'dispatch_documents()'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
end $$;

select cron.schedule('smileyobu_documents', '7 * * * *', 'select public.spectrum_documents_tick()');

commit;

notify pgrst, 'reload schema';

-- Check: expect 3 x OK. The last line is only information.
select 'Riders can send documents' as "check", case when to_regprocedure('public.rider_send_document(text,text,date)') is not null
  and exists (select 1 from pg_policies where schemaname = 'storage' and policyname = 'rider docs: staff upload for a rider') then 'OK' else 'PROBLEM' end as result
union all select 'Reminders every hour', case when exists (select 1 from cron.job where jobname = 'smileyobu_documents') then 'OK' else 'PROBLEM' end
union all select 'No offers with expired documents', case when pg_get_functiondef('public.spectrum_dispatch_tick()'::regprocedure) like '%spectrum_papers_ok%' then 'OK' else 'PROBLEM' end
union all select 'Riders with an expired document now', (select count(*) from public.riders r where r.approved_at is not null and r.left_at is null and not public.spectrum_papers_ok(r.user_id))::text;
