-- Spectrum Delivery Phase 1: foundational schema, not a production launch migration.
-- Apply to a NEW development Supabase project. All operational writes must go through
-- authenticated, server-authorized endpoints; never expose service_role in Flutter.
create extension if not exists pgcrypto;

create type public.app_role as enum ('customer','rider','dispatcher','admin');
create type public.delivery_status as enum ('submitted','assigned','heading_to_pickup','collected','on_the_way','delivered','cancelled');
create type public.offer_status as enum ('pending','accepted','rejected','expired','withdrawn','released','completed');
create type public.issue_status as enum ('open','resolved','released');

create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null check (length(btrim(full_name)) > 0),
  phone text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
-- Role grants must be administered server-side; users cannot grant themselves rider/dispatcher.
create table public.user_roles (
  user_id uuid not null references public.profiles(id) on delete cascade,
  role public.app_role not null,
  granted_at timestamptz not null default now(),
  primary key (user_id,role)
);
create table public.riders (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  approved_at timestamptz,
  suspended_at timestamptz,
  created_at timestamptz not null default now()
);

create table public.deliveries (
  id uuid primary key default gen_random_uuid(),
  reference text not null unique default ('SD-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,16))),
  customer_id uuid references public.profiles(id) on delete set null,
  -- Guest identity is NOT a login. Guest creation must pass through rate-limited server endpoint.
  guest_contact_token_hash text,
  sender_name text not null check (length(btrim(sender_name)) > 0),
  recipient_name text not null check (length(btrim(recipient_name)) > 0),
  sender_phones text[] not null default '{}',
  recipient_phones text[] not null default '{}',
  pickup_label text not null,
  pickup_lat double precision,
  pickup_lng double precision,
  destination_label text not null,
  destination_lat double precision,
  destination_lng double precision,
  parcel_category text,
  parcel_description text,
  parcel_size text,
  fragile boolean not null default false,
  estimated_km numeric(10,2) check (estimated_km is null or estimated_km >= 0),
  estimated_fee_gmd numeric(12,2) check (estimated_fee_gmd is null or estimated_fee_gmd >= 0),
  actual_distance_km numeric(10,2) check (actual_distance_km is null or actual_distance_km >= 0),
  final_paid_gmd numeric(12,2) check (final_paid_gmd is null or final_paid_gmd >= 0),
  payment_timing_preference text,
  payment_method_preference text,
  status public.delivery_status not null default 'submitted',
  submitted_at timestamptz not null default now(),
  collected_at timestamptz,
  delivery_started_at timestamptz,
  delivered_at timestamptz,
  cancelled_at timestamptz,
  updated_at timestamptz not null default now(),
  check ((pickup_lat is null and pickup_lng is null) or
         (pickup_lat between -90 and 90 and pickup_lng between -180 and 180)),
  check ((destination_lat is null and destination_lng is null) or
         (destination_lat between -90 and 90 and destination_lng between -180 and 180))
);
create index deliveries_customer_time_idx on public.deliveries(customer_id,submitted_at desc);
create index deliveries_status_time_idx on public.deliveries(status,submitted_at desc);

create table public.delivery_offers (
  id uuid primary key default gen_random_uuid(),
  delivery_id uuid not null references public.deliveries(id) on delete restrict,
  rider_id uuid not null references public.riders(user_id) on delete restrict,
  status public.offer_status not null default 'pending',
  offered_at timestamptz not null default now(),
  decided_at timestamptz,
  rejection_reason text,
  released_at timestamptz,
  completed_at timestamptz,
  unique(delivery_id,rider_id,offered_at)
);
-- Database-level backstop: no two accepted, unfinished, unreleased offers per rider.
create unique index one_active_delivery_per_rider on public.delivery_offers(rider_id)
  where status = 'accepted';
-- No simultaneous active accepted assignment for a delivery.
create unique index one_active_rider_per_delivery on public.delivery_offers(delivery_id)
  where status = 'accepted';
create index delivery_offers_rider_time_idx on public.delivery_offers(rider_id,offered_at desc);

create table public.delivery_issues (
  id uuid primary key default gen_random_uuid(),
  delivery_id uuid not null references public.deliveries(id) on delete restrict,
  offer_id uuid references public.delivery_offers(id) on delete restrict,
  reported_by uuid references public.profiles(id) on delete set null,
  stage public.delivery_status not null,
  reason text not null check (length(btrim(reason)) > 0),
  category text,
  requires_assistance boolean not null default false,
  assistance_requested_at timestamptz,
  status public.issue_status not null default 'open',
  reported_at timestamptz not null default now(),
  resolved_at timestamptz,
  resolution_note text,
  resolved_by uuid references public.profiles(id) on delete set null
);
create index delivery_issues_open_idx on public.delivery_issues(status,reported_at desc);

create table public.delivery_events (
  id bigint generated always as identity primary key,
  delivery_id uuid not null references public.deliveries(id) on delete restrict,
  actor_id uuid references public.profiles(id) on delete set null,
  event_type text not null,
  from_status public.delivery_status,
  to_status public.delivery_status,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index delivery_events_history_idx on public.delivery_events(delivery_id,created_at,id);

create function public.has_role(requested public.app_role) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.user_roles ur
    where ur.user_id = (select auth.uid()) and ur.role = requested);
$$;
revoke all on function public.has_role(public.app_role) from public;
grant execute on function public.has_role(public.app_role) to authenticated;

alter table public.profiles enable row level security;
alter table public.user_roles enable row level security;
alter table public.riders enable row level security;
alter table public.deliveries enable row level security;
alter table public.delivery_offers enable row level security;
alter table public.delivery_issues enable row level security;
alter table public.delivery_events enable row level security;

create policy profiles_read_self_or_dispatch on public.profiles for select to authenticated
 using (id = (select auth.uid()) or public.has_role('dispatcher') or public.has_role('admin'));
create policy roles_read_self_or_admin on public.user_roles for select to authenticated
 using (user_id = (select auth.uid()) or public.has_role('admin'));
create policy riders_read_self_or_dispatch on public.riders for select to authenticated
 using (user_id = (select auth.uid()) or public.has_role('dispatcher') or public.has_role('admin'));
create policy deliveries_read_authorized on public.deliveries for select to authenticated using (
  customer_id = (select auth.uid()) or public.has_role('dispatcher') or public.has_role('admin')
  or exists(select 1 from public.delivery_offers o where o.delivery_id = id and o.rider_id = (select auth.uid()))
);
create policy offers_read_authorized on public.delivery_offers for select to authenticated using (
  rider_id = (select auth.uid()) or public.has_role('dispatcher') or public.has_role('admin')
);
create policy issues_read_authorized on public.delivery_issues for select to authenticated using (
  public.has_role('dispatcher') or public.has_role('admin')
  or exists(select 1 from public.deliveries d where d.id = delivery_id and d.customer_id = (select auth.uid()))
  or exists(select 1 from public.delivery_offers o where o.delivery_id = delivery_issues.delivery_id and o.rider_id = (select auth.uid()))
);
create policy events_read_authorized on public.delivery_events for select to authenticated using (
  public.has_role('dispatcher') or public.has_role('admin')
  or exists(select 1 from public.deliveries d where d.id = delivery_id and d.customer_id = (select auth.uid()))
  or exists(select 1 from public.delivery_offers o where o.delivery_id = delivery_events.delivery_id and o.rider_id = (select auth.uid()))
);
-- No client-side INSERT/UPDATE/DELETE policies intentionally: mutations are server-mediated.
-- Guest tracking must use a separate token-verifying, field-limited server endpoint.
