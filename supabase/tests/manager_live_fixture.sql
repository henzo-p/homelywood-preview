-- Only for disposable validation after GoTrue creates auth.users.
create or replace function auth.uid() returns uuid language sql stable set search_path = ''
as $$ select coalesce(nullif(current_setting('request.jwt.claim.sub', true), ''),
                      nullif(current_setting('request.jwt.claims', true), '')::jsonb->>'sub')::uuid $$;
grant usage on schema auth to anon, authenticated;
grant execute on function auth.uid() to anon, authenticated;
create table public.profiles (
  id uuid primary key references auth.users, active boolean not null,
  is_manager boolean not null, is_admin boolean not null
);
alter table public.profiles enable row level security;
create function public.is_homelywood_manager() returns boolean language sql stable security definer
set search_path = '' as $$
  select exists (select 1 from public.profiles p where p.id=(select auth.uid())
    and p.active and (p.is_manager or p.is_admin))
$$;
create function public.is_homelywood_admin() returns boolean language sql stable security definer
set search_path = '' as $$
  select exists (select 1 from public.profiles p where p.id=(select auth.uid()) and p.active and p.is_admin)
$$;
revoke all on function public.is_homelywood_manager(),public.is_homelywood_admin() from public,anon;
grant execute on function public.is_homelywood_manager(),public.is_homelywood_admin() to authenticated;
create table public.categories (
  id uuid primary key, name text not null, slug text not null, sort_order integer not null default 0,
  active boolean not null default true, bacco_code integer
);
create table public.products (
  id uuid primary key, category_id uuid not null references public.categories, bacco_code integer,
  name text not null, description text, price numeric(10,2) not null, available boolean not null default true,
  takeaway_allowed boolean not null default true, delivery_allowed boolean not null default true,
  sort_order integer not null default 0, bacco_group_code integer, updated_at timestamptz not null default now()
);
alter table public.categories enable row level security;
alter table public.products enable row level security;
alter default privileges in schema public grant select,insert,update,delete on tables to authenticated;
grant select,update on public.products,public.categories to authenticated;
insert into public.categories(id,name,slug) values ('10000000-0000-0000-0000-000000000001','Fixture category','fixture');
insert into public.products(id,category_id,bacco_code,name,price) values
 ('20000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001',101,'Fixture product',10),
 ('20000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001',102,'Fixture product 2',11);
update public.products set available=false where bacco_code=102;
alter publication supabase_realtime add table public.products,public.categories;
