-- Staging schema: Manager menu, pricing, add-ons and price-change outbox.
alter table public.categories
  add column if not exists dine_in_allowed boolean not null default true,
  add column if not exists takeaway_allowed boolean not null default true,
  add column if not exists delivery_allowed boolean not null default true;

alter table public.products
  add column if not exists display_name text,
  add column if not exists display_description text,
  add column if not exists display_price numeric(10,2),
  add column if not exists dine_in_override boolean,
  add column if not exists takeaway_override boolean,
  add column if not exists delivery_override boolean,
  add column if not exists afterparty_eligible boolean not null default false;

alter table public.products add constraint products_display_price_nonnegative check (display_price is null or display_price >= 0);

create table if not exists public.manager_pricing_settings (
  id boolean primary key default true check (id = true),
  afterparty_enabled boolean not null default false,
  afterparty_start_time time not null default time '02:00',
  afterparty_end_time time not null default time '11:00',
  afterparty_percent numeric(6,2) not null default 30.00 check (afterparty_percent >= 0 and afterparty_percent <= 500),
  timezone text not null default 'Europe/Rome',
  rounding_mode text not null default 'tiered' check (rounding_mode in ('tiered','fixed','none')),
  rounding_threshold numeric(10,2) not null default 10.00 check (rounding_threshold >= 0),
  rounding_step_below numeric(10,2) not null default 0.50 check (rounding_step_below > 0),
  rounding_step_at_or_above numeric(10,2) not null default 1.00 check (rounding_step_at_or_above > 0),
  rounding_step_fixed numeric(10,2) not null default 0.50 check (rounding_step_fixed > 0),
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users(id)
);
insert into public.manager_pricing_settings(id) values(true) on conflict(id) do nothing;

create table if not exists public.manager_addon_groups (
  id uuid primary key default gen_random_uuid(), name text not null, description text,
  active boolean not null default true, required boolean not null default false,
  min_select integer not null default 0 check(min_select>=0),
  max_select integer check(max_select is null or max_select>=min_select),
  allow_quantity boolean not null default false, sort_order integer not null default 0,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create table if not exists public.manager_addons (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.manager_addon_groups(id) on delete cascade,
  name text not null, description text, price numeric(10,2) not null default 0 check(price>=0),
  active boolean not null default true, afterparty_eligible boolean not null default true,
  sort_order integer not null default 0, created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table if not exists public.manager_category_addon_groups (
  category_id uuid not null references public.categories(id) on delete cascade,
  group_id uuid not null references public.manager_addon_groups(id) on delete cascade,
  created_at timestamptz not null default now(), primary key(category_id,group_id)
);
create table if not exists public.manager_product_addon_groups (
  product_id uuid not null references public.products(id) on delete cascade,
  group_id uuid not null references public.manager_addon_groups(id) on delete cascade,
  created_at timestamptz not null default now(), primary key(product_id,group_id)
);
create table if not exists public.manager_product_addon_exclusions (
  product_id uuid not null references public.products(id) on delete cascade,
  addon_id uuid not null references public.manager_addons(id) on delete cascade,
  created_at timestamptz not null default now(), primary key(product_id,addon_id)
);
create table if not exists public.manager_catalog_audit (
  id uuid primary key default gen_random_uuid(),
  entity_type text not null check(entity_type in ('product','category','addon','addon_group','pricing_settings')),
  entity_id uuid, action text not null check(action in ('INSERT','UPDATE','DELETE')),
  old_values jsonb, new_values jsonb, changed_by uuid references auth.users(id),
  created_at timestamptz not null default now()
);
create table if not exists public.manager_price_change_batches (
  id uuid primary key default gen_random_uuid(), changed_by uuid references auth.users(id),
  created_at timestamptz not null default now(),
  email_status text not null default 'pending' check(email_status in ('pending','sent','failed','not_configured')),
  email_error text
);
create table if not exists public.manager_price_change_items (
  id uuid primary key default gen_random_uuid(),
  batch_id uuid not null references public.manager_price_change_batches(id) on delete cascade,
  entity_type text not null check(entity_type in ('product','addon')), entity_id uuid not null,
  bacco_code integer, item_name text not null, old_price numeric(10,2) not null, new_price numeric(10,2) not null
);
create index if not exists manager_addons_group_active_idx on public.manager_addons(group_id,active,sort_order);
create index if not exists manager_catalog_audit_created_idx on public.manager_catalog_audit(created_at desc);
create index if not exists manager_price_change_items_batch_idx on public.manager_price_change_items(batch_id);

alter table public.manager_pricing_settings enable row level security;
alter table public.manager_addon_groups enable row level security;
alter table public.manager_addons enable row level security;
alter table public.manager_category_addon_groups enable row level security;
alter table public.manager_product_addon_groups enable row level security;
alter table public.manager_product_addon_exclusions enable row level security;
alter table public.manager_catalog_audit enable row level security;
alter table public.manager_price_change_batches enable row level security;
alter table public.manager_price_change_items enable row level security;

create policy "Managers read all categories" on public.categories for select to authenticated using((select public.is_homelywood_manager()));
create policy "Managers update categories" on public.categories for update to authenticated using((select public.is_homelywood_manager())) with check((select public.is_homelywood_manager()));
create policy "Managers read all products" on public.products for select to authenticated using((select public.is_homelywood_manager()));
create policy "Managers update products" on public.products for update to authenticated using((select public.is_homelywood_manager())) with check((select public.is_homelywood_manager()));

create policy "Public read pricing settings" on public.manager_pricing_settings for select to anon,authenticated using(true);
create policy "Managers update pricing settings" on public.manager_pricing_settings for update to authenticated using((select public.is_homelywood_manager())) with check((select public.is_homelywood_manager()));
create policy "Public read active addon groups" on public.manager_addon_groups for select to anon,authenticated using(active or (select public.is_homelywood_manager()));
create policy "Managers manage addon groups" on public.manager_addon_groups for all to authenticated using((select public.is_homelywood_manager())) with check((select public.is_homelywood_manager()));
create policy "Public read active addons" on public.manager_addons for select to anon,authenticated using(active or (select public.is_homelywood_manager()));
create policy "Managers manage addons" on public.manager_addons for all to authenticated using((select public.is_homelywood_manager())) with check((select public.is_homelywood_manager()));
create policy "Public read category addon assignments" on public.manager_category_addon_groups for select to anon,authenticated using(true);
create policy "Managers manage category addon assignments" on public.manager_category_addon_groups for all to authenticated using((select public.is_homelywood_manager())) with check((select public.is_homelywood_manager()));
create policy "Public read product addon assignments" on public.manager_product_addon_groups for select to anon,authenticated using(true);
create policy "Managers manage product addon assignments" on public.manager_product_addon_groups for all to authenticated using((select public.is_homelywood_manager())) with check((select public.is_homelywood_manager()));
create policy "Public read product addon exclusions" on public.manager_product_addon_exclusions for select to anon,authenticated using(true);
create policy "Managers manage product addon exclusions" on public.manager_product_addon_exclusions for all to authenticated using((select public.is_homelywood_manager())) with check((select public.is_homelywood_manager()));
create policy "Managers read catalog audit" on public.manager_catalog_audit for select to authenticated using((select public.is_homelywood_manager()));
create policy "Managers insert catalog audit" on public.manager_catalog_audit for insert to authenticated with check((select public.is_homelywood_manager()));
create policy "Managers read price change batches" on public.manager_price_change_batches for select to authenticated using((select public.is_homelywood_manager()));
create policy "Managers insert price change batches" on public.manager_price_change_batches for insert to authenticated with check((select public.is_homelywood_manager()));
create policy "Managers update price change batches" on public.manager_price_change_batches for update to authenticated using((select public.is_homelywood_manager())) with check((select public.is_homelywood_manager()));
create policy "Managers read price change items" on public.manager_price_change_items for select to authenticated using((select public.is_homelywood_manager()));
create policy "Managers insert price change items" on public.manager_price_change_items for insert to authenticated with check((select public.is_homelywood_manager()));

grant select,update on public.products to authenticated;
grant select,update on public.categories to authenticated;
grant select on public.manager_pricing_settings to anon,authenticated;
grant update on public.manager_pricing_settings to authenticated;
grant select,insert,update,delete on public.manager_addon_groups,public.manager_addons,public.manager_category_addon_groups,public.manager_product_addon_groups,public.manager_product_addon_exclusions to authenticated;
grant select on public.manager_addon_groups,public.manager_addons,public.manager_category_addon_groups,public.manager_product_addon_groups,public.manager_product_addon_exclusions to anon;
grant select,insert,update on public.manager_catalog_audit to authenticated;
grant select,insert,update on public.manager_price_change_batches to authenticated;
grant select,insert on public.manager_price_change_items to authenticated;

create or replace function public.manager_save_product_batch(p_changes jsonb)
returns uuid language plpgsql security invoker set search_path=''
as $function$
declare item jsonb; current_row public.products%rowtype; next_price numeric(10,2); batch_id uuid:=null;
begin
 if (select auth.uid()) is null or not public.is_homelywood_manager() then raise exception 'not_authorized' using errcode='42501'; end if;
 if jsonb_typeof(p_changes)<>'array' then raise exception 'invalid_changes' using errcode='22023'; end if;
 for item in select value from jsonb_array_elements(p_changes) loop
  select * into current_row from public.products where id=(item->>'id')::uuid for update;
  if not found then raise exception 'product_not_found: %',item->>'id' using errcode='P0002'; end if;
  if item ? 'display_price' and item->'display_price'<>'null'::jsonb then
   next_price:=(item->>'display_price')::numeric;
   if next_price<0 then raise exception 'invalid_price' using errcode='22023'; end if;
   if next_price<>coalesce(current_row.display_price,current_row.price) then
    if batch_id is null then insert into public.manager_price_change_batches(changed_by) values((select auth.uid())) returning id into batch_id; end if;
    insert into public.manager_price_change_items(batch_id,entity_type,entity_id,bacco_code,item_name,old_price,new_price)
    values(batch_id,'product',current_row.id,current_row.bacco_code,coalesce(nullif(current_row.display_name,''),current_row.name),coalesce(current_row.display_price,current_row.price),next_price);
   end if;
  end if;
  update public.products set
   display_name=case when item?'display_name' then nullif(btrim(item->>'display_name'),'') else display_name end,
   display_description=case when item?'display_description' then nullif(btrim(item->>'display_description'),'') else display_description end,
   display_price=case when item?'display_price' then (case when item->'display_price'='null'::jsonb then null else (item->>'display_price')::numeric end) else display_price end,
   available=case when item?'available' then (item->>'available')::boolean else available end,
   dine_in_override=case when item?'dine_in_override' then (case when item->'dine_in_override'='null'::jsonb then null else (item->>'dine_in_override')::boolean end) else dine_in_override end,
   takeaway_override=case when item?'takeaway_override' then (case when item->'takeaway_override'='null'::jsonb then null else (item->>'takeaway_override')::boolean end) else takeaway_override end,
   delivery_override=case when item?'delivery_override' then (case when item->'delivery_override'='null'::jsonb then null else (item->>'delivery_override')::boolean end) else delivery_override end,
   afterparty_eligible=case when item?'afterparty_eligible' then (item->>'afterparty_eligible')::boolean else afterparty_eligible end,
   updated_at=now() where id=current_row.id;
 end loop;
 return batch_id;
end;$function$;
revoke all on function public.manager_save_product_batch(jsonb) from public,anon;
grant execute on function public.manager_save_product_batch(jsonb) to authenticated;
