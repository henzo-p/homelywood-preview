-- Consolidated read policies and audit triggers.
drop policy if exists "Public read active categories" on public.categories;
drop policy if exists "Managers read all categories" on public.categories;
create policy "Read categories by visibility" on public.categories for select to anon,authenticated using(active or (select public.is_homelywood_manager()));
drop policy if exists "Public read available products" on public.products;
drop policy if exists "Managers read all products" on public.products;
create policy "Read products by visibility" on public.products for select to anon,authenticated using(
 (available and exists(select 1 from public.categories c where c.id=products.category_id and c.active))
 or (select public.is_homelywood_manager())
);
drop policy if exists "Public read active addon groups" on public.manager_addon_groups;
drop policy if exists "Managers manage addon groups" on public.manager_addon_groups;
create policy "Read addon groups by visibility" on public.manager_addon_groups for select to anon,authenticated using(active or (select public.is_homelywood_manager()));
create policy "Managers insert addon groups" on public.manager_addon_groups for insert to authenticated with check((select public.is_homelywood_manager()));
create policy "Managers update addon groups" on public.manager_addon_groups for update to authenticated using((select public.is_homelywood_manager())) with check((select public.is_homelywood_manager()));
create policy "Managers delete addon groups" on public.manager_addon_groups for delete to authenticated using((select public.is_homelywood_manager()));
drop policy if exists "Public read active addons" on public.manager_addons;
drop policy if exists "Managers manage addons" on public.manager_addons;
create policy "Read addons by visibility" on public.manager_addons for select to anon,authenticated using(active or (select public.is_homelywood_manager()));
create policy "Managers insert addons" on public.manager_addons for insert to authenticated with check((select public.is_homelywood_manager()));
create policy "Managers update addons" on public.manager_addons for update to authenticated using((select public.is_homelywood_manager())) with check((select public.is_homelywood_manager()));
create policy "Managers delete addons" on public.manager_addons for delete to authenticated using((select public.is_homelywood_manager()));
drop policy if exists "Managers manage category addon assignments" on public.manager_category_addon_groups;
create policy "Managers insert category addon assignments" on public.manager_category_addon_groups for insert to authenticated with check((select public.is_homelywood_manager()));
create policy "Managers update category addon assignments" on public.manager_category_addon_groups for update to authenticated using((select public.is_homelywood_manager())) with check((select public.is_homelywood_manager()));
create policy "Managers delete category addon assignments" on public.manager_category_addon_groups for delete to authenticated using((select public.is_homelywood_manager()));
drop policy if exists "Managers manage product addon assignments" on public.manager_product_addon_groups;
create policy "Managers insert product addon assignments" on public.manager_product_addon_groups for insert to authenticated with check((select public.is_homelywood_manager()));
create policy "Managers update product addon assignments" on public.manager_product_addon_groups for update to authenticated using((select public.is_homelywood_manager())) with check((select public.is_homelywood_manager()));
create policy "Managers delete product addon assignments" on public.manager_product_addon_groups for delete to authenticated using((select public.is_homelywood_manager()));
drop policy if exists "Managers manage product addon exclusions" on public.manager_product_addon_exclusions;
create policy "Managers insert product addon exclusions" on public.manager_product_addon_exclusions for insert to authenticated with check((select public.is_homelywood_manager()));
create policy "Managers update product addon exclusions" on public.manager_product_addon_exclusions for update to authenticated using((select public.is_homelywood_manager())) with check((select public.is_homelywood_manager()));
create policy "Managers delete product addon exclusions" on public.manager_product_addon_exclusions for delete to authenticated using((select public.is_homelywood_manager()));

create or replace function public.capture_manager_catalog_audit()
returns trigger language plpgsql security definer set search_path=''
as $function$
declare v_entity_type text; v_entity_id uuid;
begin
 v_entity_type:=case TG_TABLE_NAME when 'products' then 'product' when 'categories' then 'category' when 'manager_addons' then 'addon' when 'manager_addon_groups' then 'addon_group' else 'pricing_settings' end;
 if TG_TABLE_NAME='manager_pricing_settings' then v_entity_id:=null;
 elsif TG_OP='DELETE' then v_entity_id:=(to_jsonb(OLD)->>'id')::uuid;
 else v_entity_id:=(to_jsonb(NEW)->>'id')::uuid; end if;
 insert into public.manager_catalog_audit(entity_type,entity_id,action,old_values,new_values,changed_by)
 values(v_entity_type,v_entity_id,TG_OP,case when TG_OP in('UPDATE','DELETE') then to_jsonb(OLD) else null end,case when TG_OP in('INSERT','UPDATE') then to_jsonb(NEW) else null end,(select auth.uid()));
 if TG_OP='DELETE' then return OLD; end if; return NEW;
end;$function$;
revoke all on function public.capture_manager_catalog_audit() from public,anon,authenticated;
drop trigger if exists audit_products_manager_changes on public.products;
create trigger audit_products_manager_changes after insert or update or delete on public.products for each row execute function public.capture_manager_catalog_audit();
drop trigger if exists audit_categories_manager_changes on public.categories;
create trigger audit_categories_manager_changes after insert or update or delete on public.categories for each row execute function public.capture_manager_catalog_audit();
drop trigger if exists audit_manager_addons_changes on public.manager_addons;
create trigger audit_manager_addons_changes after insert or update or delete on public.manager_addons for each row execute function public.capture_manager_catalog_audit();
drop trigger if exists audit_manager_addon_groups_changes on public.manager_addon_groups;
create trigger audit_manager_addon_groups_changes after insert or update or delete on public.manager_addon_groups for each row execute function public.capture_manager_catalog_audit();
drop trigger if exists audit_manager_pricing_settings_changes on public.manager_pricing_settings;
create trigger audit_manager_pricing_settings_changes after update on public.manager_pricing_settings for each row execute function public.capture_manager_catalog_audit();

create index if not exists manager_catalog_audit_changed_by_idx on public.manager_catalog_audit(changed_by);
create index if not exists manager_category_addon_groups_group_idx on public.manager_category_addon_groups(group_id);
create index if not exists manager_price_change_batches_changed_by_idx on public.manager_price_change_batches(changed_by);
create index if not exists manager_pricing_settings_updated_by_idx on public.manager_pricing_settings(updated_by);
create index if not exists manager_product_addon_exclusions_addon_idx on public.manager_product_addon_exclusions(addon_id);
create index if not exists manager_product_addon_groups_group_idx on public.manager_product_addon_groups(group_id);
