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
  if item?'display_price' then
   next_price:=case when item->'display_price'='null'::jsonb then current_row.price else (item->>'display_price')::numeric end;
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
create or replace function public.manager_set_addon_group_assignments(p_group_id uuid,p_category_ids uuid[] default '{}',p_product_ids uuid[] default '{}')
returns void language plpgsql security invoker set search_path=''
as $function$
begin
 if (select auth.uid()) is null or not public.is_homelywood_manager() then raise exception 'not_authorized' using errcode='42501'; end if;
 if not exists(select 1 from public.manager_addon_groups where id=p_group_id) then raise exception 'addon_group_not_found' using errcode='P0002'; end if;
 delete from public.manager_category_addon_groups where group_id=p_group_id;
 delete from public.manager_product_addon_groups where group_id=p_group_id;
 insert into public.manager_category_addon_groups(category_id,group_id) select distinct x,p_group_id from unnest(coalesce(p_category_ids,'{}'::uuid[])) as x on conflict do nothing;
 insert into public.manager_product_addon_groups(product_id,group_id) select distinct x,p_group_id from unnest(coalesce(p_product_ids,'{}'::uuid[])) as x on conflict do nothing;
end;$function$;
revoke all on function public.manager_save_product_batch(jsonb) from public,anon;
grant execute on function public.manager_save_product_batch(jsonb) to authenticated;
revoke all on function public.manager_set_addon_group_assignments(uuid,uuid[],uuid[]) from public,anon;
grant execute on function public.manager_set_addon_group_assignments(uuid,uuid[],uuid[]) to authenticated;
