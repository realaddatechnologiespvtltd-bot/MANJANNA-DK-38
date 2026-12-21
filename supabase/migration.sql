-- Smart Household Service & Tracking System
-- Run in Supabase SQL Editor as project owner. Uses Supabase Auth + PostgreSQL RLS.
create extension if not exists pgcrypto;

do $$ begin create type public.app_role as enum ('master_admin','volunteer'); exception when duplicate_object then null; end $$;
do $$ begin create type public.household_status as enum ('pending','completed','flagged'); exception when duplicate_object then null; end $$;

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null default 'New user', email text not null unique,
  role public.app_role not null default 'volunteer', active boolean not null default true,
  created_at timestamptz not null default now()
);
create table if not exists public.booths (
  id uuid primary key default gen_random_uuid(), booth_number int not null unique check (booth_number between 1 and 10),
  name text not null, created_at timestamptz not null default now()
);
create table if not exists public.volunteer_booths (
  volunteer_id uuid not null references public.profiles(id) on delete cascade,
  booth_id uuid not null references public.booths(id) on delete cascade,
  assigned_at timestamptz not null default now(), primary key(volunteer_id,booth_id)
);
create table if not exists public.households (
  id uuid primary key default gen_random_uuid(), household_code text not null unique,
  head_name text not null, phone text, address text not null,
  booth_id uuid not null references public.booths(id), status public.household_status not null default 'pending',
  last_visit_at timestamptz, created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create table if not exists public.qr_tokens (
  id uuid primary key default gen_random_uuid(), household_id uuid not null references public.households(id) on delete cascade,
  token_hash text not null unique, issued_by uuid not null references public.profiles(id),
  expires_at timestamptz not null default (now() + interval '365 days'), used_at timestamptz,
  created_at timestamptz not null default now()
);
create table if not exists public.service_visits (
  id uuid primary key default gen_random_uuid(), household_id uuid not null references public.households(id),
  volunteer_id uuid not null references public.profiles(id), method text not null check(method in ('qr_scan','manual_admin')),
  verified boolean not null default true, evidence_url text, visited_at timestamptz not null default now()
);
create table if not exists public.audit_logs (
  id bigint generated always as identity primary key, actor_id uuid references public.profiles(id),
  action text not null, entity_type text not null, entity_id uuid, details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists households_booth_idx on public.households(booth_id);
create index if not exists visits_household_idx on public.service_visits(household_id,visited_at desc);
create index if not exists audit_created_idx on public.audit_logs(created_at desc);

create or replace function public.is_master_admin() returns boolean language sql stable security definer set search_path=public as $$
 select exists(select 1 from public.profiles where id=auth.uid() and role='master_admin' and active=true)
$$;
create or replace function public.can_access_booth(p_booth_id uuid) returns boolean language sql stable security definer set search_path=public as $$
 select public.is_master_admin() or exists(select 1 from public.volunteer_booths vb join public.profiles p on p.id=vb.volunteer_id where vb.volunteer_id=auth.uid() and vb.booth_id=p_booth_id and p.active=true)
$$;

-- New Auth users receive a least-privilege volunteer profile. Promote trusted admins manually.
create or replace function public.handle_new_user() returns trigger language plpgsql security definer set search_path=public as $$
begin
 insert into public.profiles(id,full_name,email,role) values(new.id,coalesce(new.raw_user_meta_data->>'full_name','New user'),new.email,'volunteer') on conflict(id) do nothing;
 return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users for each row execute procedure public.handle_new_user();

-- Issue an opaque, single-use QR token. Raw token is returned once; only its SHA-256 digest is stored.
create or replace function public.issue_household_qr(p_household_id uuid) returns text
language plpgsql security definer set search_path=public,extensions as $$
declare v_token text; v_booth uuid;
begin
 if not public.is_master_admin() then raise exception 'Only master admins can issue household QR codes'; end if;
 select booth_id into v_booth from public.households where id=p_household_id;
 if v_booth is null then raise exception 'Household not found'; end if;
 v_token := encode(gen_random_bytes(32),'hex');
 insert into public.qr_tokens(household_id,token_hash,issued_by) values(p_household_id,encode(digest(v_token,'sha256'),'hex'),auth.uid());
 insert into public.audit_logs(actor_id,action,entity_type,entity_id,details) values(auth.uid(),'qr_issued','household',p_household_id,jsonb_build_object('booth_id',v_booth));
 return v_token;
end $$;

-- The database verifies token authenticity, expiry, single use, volunteer booth assignment and records the audit event atomically.
create or replace function public.complete_household_visit(p_qr_token text,p_method text default 'qr_scan',p_evidence text default null)
returns uuid language plpgsql security definer set search_path=public,extensions as $$
declare v_qr public.qr_tokens%rowtype; v_house public.households%rowtype; v_visit uuid;
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 if p_method not in ('qr_scan','manual_admin') then raise exception 'Invalid visit method'; end if;
 if p_method='manual_admin' and not public.is_master_admin() then raise exception 'Only admins may record a manual visit'; end if;
 select * into v_qr from public.qr_tokens where token_hash=encode(digest(p_qr_token,'sha256'),'hex') and used_at is null and expires_at>now() for update;
 if not found then raise exception 'QR code is invalid, expired or already used'; end if;
 select * into v_house from public.households where id=v_qr.household_id for update;
 if not public.can_access_booth(v_house.booth_id) then raise exception 'This household is outside your assigned booth access'; end if;
 if v_house.status='completed' then raise exception 'Household already marked completed'; end if;
 insert into public.service_visits(household_id,volunteer_id,method,verified,evidence_url) values(v_house.id,auth.uid(),p_method,true,p_evidence) returning id into v_visit;
 update public.households set status='completed',last_visit_at=now(),updated_at=now() where id=v_house.id;
 update public.qr_tokens set used_at=now() where id=v_qr.id;
 insert into public.audit_logs(actor_id,action,entity_type,entity_id,details) values(auth.uid(),'household_visit_completed','household',v_house.id,jsonb_build_object('method',p_method,'visit_id',v_visit,'booth_id',v_house.booth_id,'verified',true));
 return v_visit;
end $$;

alter table public.profiles enable row level security;
alter table public.booths enable row level security;
alter table public.volunteer_booths enable row level security;
alter table public.households enable row level security;
alter table public.qr_tokens enable row level security;
alter table public.service_visits enable row level security;
alter table public.audit_logs enable row level security;

drop policy if exists "profiles read self or admin" on public.profiles;
create policy "profiles read self or admin" on public.profiles for select to authenticated using(id=auth.uid() or public.is_master_admin());
drop policy if exists "admins manage profiles" on public.profiles;
create policy "admins manage profiles" on public.profiles for all to authenticated using(public.is_master_admin()) with check(public.is_master_admin());
drop policy if exists "authenticated read booths" on public.booths;
create policy "authenticated read booths" on public.booths for select to authenticated using(true);
drop policy if exists "admins manage booths" on public.booths;
create policy "admins manage booths" on public.booths for all to authenticated using(public.is_master_admin()) with check(public.is_master_admin());
drop policy if exists "volunteer sees own assignments" on public.volunteer_booths;
create policy "volunteer sees own assignments" on public.volunteer_booths for select to authenticated using(volunteer_id=auth.uid() or public.is_master_admin());
drop policy if exists "admins manage assignments" on public.volunteer_booths;
create policy "admins manage assignments" on public.volunteer_booths for all to authenticated using(public.is_master_admin()) with check(public.is_master_admin());
drop policy if exists "households scoped read" on public.households;
create policy "households scoped read" on public.households for select to authenticated using(public.can_access_booth(booth_id));
drop policy if exists "admins manage households" on public.households;
create policy "admins manage households" on public.households for all to authenticated using(public.is_master_admin()) with check(public.is_master_admin());
drop policy if exists "visit history scoped read" on public.service_visits;
create policy "visit history scoped read" on public.service_visits for select to authenticated using(public.is_master_admin() or volunteer_id=auth.uid());
drop policy if exists "audit logs admin read" on public.audit_logs;
create policy "audit logs admin read" on public.audit_logs for select to authenticated using(public.is_master_admin());
-- No client-side policies for QR tokens, service visit inserts, or audit writes. Use the verified RPCs.

insert into public.booths(booth_number,name) values
(1,'Booth 01'),(2,'Booth 02'),(3,'Booth 03'),(4,'Booth 04'),(5,'Booth 05'),
(6,'Booth 06'),(7,'Booth 07'),(8,'Booth 08'),(9,'Booth 09'),(10,'Booth 10')
on conflict(booth_number) do nothing;

-- Promote your first administrator after creating their account:
-- update public.profiles set role='master_admin' where email='admin@example.com';
-- Assign booth access to a volunteer:
-- insert into public.volunteer_booths(volunteer_id,booth_id)
-- select p.id,b.id from public.profiles p cross join public.booths b
-- where p.email='volunteer@example.com' and b.booth_number in (1,2);

-- Enable realtime household updates.
do $$ begin
  alter publication supabase_realtime add table public.households;
exception when duplicate_object then null;
end $$;

revoke all on function public.issue_household_qr(uuid) from public, anon;
revoke all on function public.complete_household_visit(text,text,text) from public, anon;
grant execute on function public.issue_household_qr(uuid) to authenticated;
grant execute on function public.complete_household_visit(text,text,text) to authenticated;
