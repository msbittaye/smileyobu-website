-- Spectrum Delivery v0.2: starter schema for a NEW Supabase project.
-- Run in a development project first. Do not expose service_role credentials in mobile apps.
create extension if not exists pgcrypto;
create extension if not exists postgis;

create type public.location_method as enum ('map','plus_code','gps','address','description');
create type public.delivery_status as enum ('draft','searching','assigned','at_pickup','collected','in_transit','delivered','cancelled','dispatch_review');
create type public.offer_status as enum ('pending','accepted','rejected','expired');

create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null default '',
  phone text,
  created_at timestamptz not null default now()
);
create table public.riders (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  available boolean not null default false,
  vehicle_capacity_kg numeric(8,2),
  approved boolean not null default false
);
create table public.settlements (
  id bigint generated always as identity primary key,
  name text not null,
  region text,
  aliases text[] not null default '{}',
  approximate_point geography(Point,4326)
);
create index settlements_name_idx on public.settlements (lower(name));
create table public.delivery_locations (
  id uuid primary key default gen_random_uuid(),
  method public.location_method not null,
  settlement_id bigint references public.settlements(id),
  free_text_settlement text,
  area text,
  directions text,
  raw_reference text,
  contact_phone text,
  verified_point geography(Point,4326),
  constraint location_has_reference check (
    (method = 'description' and (settlement_id is not null or nullif(trim(free_text_settlement),'') is not null))
    or (method <> 'description' and nullif(trim(raw_reference),'') is not null)
  )
);
create table public.deliveries (
  id uuid primary key default gen_random_uuid(),
  customer_id uuid not null references public.profiles(id),
  pickup_id uuid not null references public.delivery_locations(id),
  destination_id uuid not null references public.delivery_locations(id),
  parcel_description text not null,
  parcel_category text not null,
  approximate_size text,
  weight_kg numeric(8,2) check (weight_kg >= 0),
  length_cm numeric(8,2) check (length_cm >= 0),
  width_cm numeric(8,2) check (width_cm >= 0),
  height_cm numeric(8,2) check (height_cm >= 0),
  status public.delivery_status not null default 'draft',
  assigned_rider_id uuid references public.riders(user_id),
  estimated_km numeric(9,3) check (estimated_km >= 0),
  quoted_gmd numeric(10,2) check (quoted_gmd >= 0),
  provisional boolean not null default true,
  created_at timestamptz not null default now()
);
create table public.assignment_offers (
  id uuid primary key default gen_random_uuid(),
  delivery_id uuid not null references public.deliveries(id) on delete cascade,
  rider_id uuid not null references public.riders(user_id),
  status public.offer_status not null default 'pending',
  rejection_reason text,
  expires_at timestamptz not null,
  responded_at timestamptz,
  created_at timestamptz not null default now()
);
create unique index one_pending_offer_per_delivery on public.assignment_offers(delivery_id) where status='pending';
create unique index one_accepted_offer_per_delivery on public.assignment_offers(delivery_id) where status='accepted';
create index assignment_offers_rider_status_idx on public.assignment_offers(rider_id,status);
create table public.delivery_events (
  id bigint generated always as identity primary key,
  delivery_id uuid not null references public.deliveries(id) on delete cascade,
  event_type text not null,
  actor_id uuid references public.profiles(id),
  detail jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

-- RLS: customers see their own deliveries; riders see only their own offers.
-- Writes to dispatch tables and assignment changes MUST occur through trusted backend.
alter table public.profiles enable row level security;
alter table public.riders enable row level security;
alter table public.settlements enable row level security;
alter table public.delivery_locations enable row level security;
alter table public.deliveries enable row level security;
alter table public.assignment_offers enable row level security;
alter table public.delivery_events enable row level security;
create policy own_profile_read on public.profiles for select to authenticated using (id=auth.uid());
create policy own_profile_insert on public.profiles for insert to authenticated with check (id=auth.uid());
create policy own_profile_update on public.profiles for update to authenticated using (id=auth.uid()) with check (id=auth.uid());
create policy settlement_read on public.settlements for select to authenticated using (true);
create policy own_delivery_read on public.deliveries for select to authenticated using (customer_id=auth.uid() or assigned_rider_id=auth.uid());
create policy own_offer_read on public.assignment_offers for select to authenticated using (rider_id=auth.uid());
create policy own_rider_read on public.riders for select to authenticated using (user_id=auth.uid());
create policy own_delivery_events_read on public.delivery_events for select to authenticated using (
  exists (select 1 from public.deliveries d where d.id=delivery_id and (d.customer_id=auth.uid() or d.assigned_rider_id=auth.uid()))
);

-- Backend-only atomic acceptance. Invoke from a trusted service after verifying the
-- authenticated rider identity; do not expose EXECUTE to anon/authenticated.
create or replace function public.accept_assignment_backend(p_offer_id uuid, p_rider_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_delivery uuid;
begin
  select delivery_id into v_delivery from public.assignment_offers
  where id=p_offer_id and rider_id=p_rider_id and status='pending'
    and expires_at>now() for update;
  if v_delivery is null then return false; end if;
  perform 1 from public.deliveries where id=v_delivery and status='searching'
    and assigned_rider_id is null for update;
  if not found then return false; end if;
  update public.assignment_offers set status='accepted',responded_at=now()
    where id=p_offer_id and status='pending';
  update public.deliveries set status='assigned',assigned_rider_id=p_rider_id where id=v_delivery;
  insert into public.delivery_events(delivery_id,event_type,actor_id)
    values(v_delivery,'assignment_accepted',p_rider_id);
  return true;
end $$;
revoke all on function public.accept_assignment_backend(uuid,uuid) from public, anon, authenticated;
-- Service backend should manage pending offer expiration/reassignment in a scheduled worker.
