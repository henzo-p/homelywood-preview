alter table public.manager_pricing_settings add column if not exists afterparty_manual_override text check(afterparty_manual_override is null or afterparty_manual_override in ('force_on','force_off'));
create or replace function public.manager_save_addon_batch(p_changes jsonb)
returns uuid language plpgsql security invoker set search_path=''
as $function$
declare item jsonb; current_row public.manager_addons%rowtype; next_price numeric(10,2); batch_id uuid:=null;
begin
 if (select auth.uid()) is null or not public.is_homelywood_manager() then raise exception 'not_authorized' using errcode='42501'; end if;
 if jsonb_typeof(p_changes)<>'array' then raise exception 'invalid_changes' using errcode='22023'; end if;
 for item in select value from jsonb_array_elements(p_changes) loop
  select * into current_row from public.manager_addons where id=(item->>'id')::uuid for update;
  if not found then raise exception 'addon_not_found: %',item->>'id' using errcode='P0002'; end if;
  if item?'price' then
   next_price:=(item->>'price')::numeric;
   if next_price<0 then raise exception 'invalid_price' using errcode='22023'; end if;
   if next_price<>current_row.price then
    if batch_id is null then insert into public.manager_price_change_batches(changed_by) values((select auth.uid())) returning id into batch_id; end if;
    insert into public.manager_price_change_items(batch_id,entity_type,entity_id,bacco_code,item_name,old_price,new_price)
    values(batch_id,'addon',current_row.id,null,current_row.name,current_row.price,next_price);
   end if;
  end if;
  update public.manager_addons set
   group_id=case when item?'group_id' then (item->>'group_id')::uuid else group_id end,
   name=case when item?'name' then btrim(item->>'name') else name end,
   description=case when item?'description' then nullif(btrim(item->>'description'),'') else description end,
   price=case when item?'price' then (item->>'price')::numeric else price end,
   active=case when item?'active' then (item->>'active')::boolean else active end,
   afterparty_eligible=case when item?'afterparty_eligible' then (item->>'afterparty_eligible')::boolean else afterparty_eligible end,
   sort_order=case when item?'sort_order' then (item->>'sort_order')::integer else sort_order end,
   updated_at=now() where id=current_row.id;
 end loop;
 return batch_id;
end;$function$;
revoke all on function public.manager_save_addon_batch(jsonb) from public,anon;
grant execute on function public.manager_save_addon_batch(jsonb) to authenticated;
