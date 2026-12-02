-- Minimal disposable PostgreSQL fixture for the prerequisites absent from Git.
-- This fixture is not a migration or a replacement for the Supabase baseline.
create role anon;
create role authenticated;
create schema auth;
create table auth.users (id uuid primary key);
create function auth.uid() returns uuid language sql stable
as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to anon, authenticated;
grant execute on function auth.uid() to anon, authenticated;
create table public.profiles (
  id uuid primary key references auth.users, active boolean not null,
  is_manager boolean not null, is_admin boolean not null
);
create function public.is_homelywood_manager() returns boolean language sql stable security definer
set search_path = '' as $$
  select exists (select 1 from public.profiles p
    where p.id = (select auth.uid()) and p.active and (p.is_manager or p.is_admin))
$$;
revoke all on function public.is_homelywood_manager() from public, anon;
grant execute on function public.is_homelywood_manager() to authenticated;
create table public.categories (id uuid primary key, active boolean not null default true);
create table public.products (
  id uuid primary key, category_id uuid not null references public.categories,
  bacco_code integer, name text not null, price numeric(10,2) not null,
  available boolean not null default true, updated_at timestamptz not null default now()
);
alter table public.categories enable row level security;
alter table public.products enable row level security;
alter default privileges in schema public grant select, insert, update, delete on tables to authenticated;
grant select, update on public.products, public.categories to authenticated;
insert into auth.users values ('00000000-0000-0000-0000-000000000001'),
 ('00000000-0000-0000-0000-000000000002'),('00000000-0000-0000-0000-000000000003'),
 ('00000000-0000-0000-0000-000000000004');
insert into public.profiles values ('00000000-0000-0000-0000-000000000001',true,true,false),
 ('00000000-0000-0000-0000-000000000002',true,false,true),
 ('00000000-0000-0000-0000-000000000003',true,false,false),
 ('00000000-0000-0000-0000-000000000004',false,true,false);
insert into public.categories values ('10000000-0000-0000-0000-000000000001'),
 ('10000000-0000-0000-0000-000000000002');
insert into public.products(id,category_id,bacco_code,name,price) values
 ('20000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001',101,'Fixture 1',10),
 ('20000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001',102,'Fixture 2',11);
