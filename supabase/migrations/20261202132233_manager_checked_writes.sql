-- Additive Manager API. Switch clients only after verifying this migration in isolation.
-- Each change supplies id, expected (the canonical values read from PostgREST),
-- and patch (only fields to change). A conflict aborts the entire request.

create function public.manager_apply_checked_batch(p_kind text, p_changes jsonb)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_table text;
  v_allowed text[];
  v_item jsonb;
  v_patch jsonb;
  v_expected jsonb;
  v_live jsonb;
  v_legacy_payload jsonb := '[]'::jsonb;
  v_id text;
  v_seen text[] := '{}';
  v_field text;
  v_columns text;
  v_count integer;
  v_id_type text := 'uuid';
begin
  if (select auth.uid()) is null or not public.is_homelywood_manager() then
    raise exception 'not_authorized' using errcode = '42501';
  end if;

  case p_kind
    when 'product' then
      v_table := 'products';
      v_allowed := array['display_name','display_description','display_price','available',
                         'dine_in_override','takeaway_override','delivery_override','afterparty_eligible'];
    when 'category' then
      v_table := 'categories';
      v_allowed := array['active','dine_in_allowed','takeaway_allowed','delivery_allowed'];
    when 'addon' then
      v_table := 'manager_addons';
      v_allowed := array['name','price','active','afterparty_eligible'];
    when 'addon_group' then
      v_table := 'manager_addon_groups';
      v_allowed := array['active'];
    when 'afterparty' then
      v_table := 'manager_pricing_settings';
      v_id_type := 'boolean';
      v_allowed := array['afterparty_enabled','afterparty_start_time','afterparty_end_time',
                         'afterparty_percent','afterparty_manual_override','rounding_mode',
                         'rounding_threshold','rounding_step_below','rounding_step_at_or_above','rounding_step_fixed'];
    when 'addon_delete' then
      v_table := 'manager_addons';
      v_allowed := array['group_id','name','description','price','active','afterparty_eligible','sort_order','updated_at'];
    else
      raise exception 'invalid_manager_change_kind' using errcode = '22023';
  end case;

  if jsonb_typeof(p_changes) is distinct from 'array' then
    raise exception 'invalid_changes' using errcode = '22023';
  end if;
  if jsonb_array_length(p_changes) = 0 then
    raise exception 'empty_batch' using errcode = '22023';
  end if;

  -- Acquire row locks in primary-key order and hold them until commit or rollback.
  for v_item in
    select value from jsonb_array_elements(p_changes)
    order by case when p_kind <> 'afterparty' then (value->>'id')::uuid end
  loop
    if jsonb_typeof(v_item) is distinct from 'object' then
      raise exception 'invalid_change' using errcode = '22023';
    end if;
    v_id := case when p_kind = 'afterparty' and v_item->'id' = 'true'::jsonb then 'true'
                 when p_kind <> 'afterparty' then ((v_item->>'id')::uuid)::text end;
    v_expected := v_item->'expected';
    v_patch := v_item->'patch';
    if v_id is null or v_id = any(v_seen) or
       jsonb_typeof(v_expected) is distinct from 'object' or
       jsonb_typeof(v_patch) is distinct from 'object' then
      raise exception 'invalid_change_or_duplicate_id' using errcode = '22023';
    end if;
    v_seen := array_append(v_seen,v_id);

    if p_kind = 'addon_delete' then
      if v_patch <> '{}'::jsonb or not v_expected ?& v_allowed or v_expected - v_allowed <> '{}'::jsonb then
        raise exception 'invalid_delete_snapshot' using errcode = '22023';
      end if;
    else
      if v_patch = '{}'::jsonb or v_patch - v_allowed <> '{}'::jsonb then
        raise exception 'invalid_patch_fields' using errcode = '22023';
      end if;
      for v_field in select jsonb_object_keys(v_patch) loop
        if not v_expected ? v_field then
          raise exception 'missing_expected_value' using errcode = '22023';
        end if;
      end loop;
      if p_kind = 'product' and v_patch->'display_price' = 'null'::jsonb and not v_expected ? 'price' then
        raise exception 'missing_expected_base_price' using errcode = '22023';
      end if;
      if v_expected - (case when p_kind = 'product' then v_allowed || array['price'] else v_allowed end) <> '{}'::jsonb then
        raise exception 'invalid_expected_fields' using errcode = '22023';
      end if;
    end if;

    execute format('select to_jsonb(row_data) from public.%I row_data where id = $1::%s for update',
                   v_table,v_id_type) into v_live using v_id;
    if v_live is null then
      raise exception 'manager_conflict' using errcode = 'PT409',
        detail = jsonb_build_object('kind',p_kind,'id',v_id,'reason','missing')::text;
    end if;
    for v_field in select jsonb_object_keys(v_expected) loop
      if v_live->v_field is distinct from v_expected->v_field then
        raise exception 'manager_conflict' using errcode = 'PT409',
          detail = jsonb_build_object('kind',p_kind,'id',v_id,'field',v_field)::text;
      end if;
    end loop;

    if p_kind in ('product','addon') then
      v_legacy_payload := v_legacy_payload || jsonb_build_array(v_patch || jsonb_build_object('id',v_id));
    elsif p_kind = 'addon_delete' then
      delete from public.manager_addons where id = v_id::uuid;
      if not found then raise exception 'manager_write_denied' using errcode = '42501'; end if;
    else
      if p_kind = 'afterparty' then
        v_patch := v_patch || jsonb_build_object('updated_at',now(),'updated_by',(select auth.uid()));
      end if;
      select string_agg(format('%1$I = patch_row.%1$I',f),', ' order by f)
        into v_columns from jsonb_object_keys(v_patch) as keys(f);
      execute format('update public.%1$I target set %2$s
                      from jsonb_populate_record(null::public.%1$I,$2) patch_row
                      where target.id = $1::%3$s',v_table,v_columns,v_id_type)
        using v_id,v_patch;
      get diagnostics v_count = row_count;
      if v_count <> 1 then raise exception 'manager_write_denied' using errcode = '42501'; end if;
    end if;
  end loop;

  if p_kind = 'product' then return public.manager_save_product_batch(v_legacy_payload); end if;
  if p_kind = 'addon' then return public.manager_save_addon_batch(v_legacy_payload); end if;
  return null;
end;
$function$;

create function public.manager_set_checked_addon_assignments(
  p_group_id uuid, p_expected_category_ids uuid[], p_expected_product_ids uuid[],
  p_category_ids uuid[], p_product_ids uuid[]
)
returns void
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_categories uuid[];
  v_products uuid[];
begin
  if (select auth.uid()) is null or not public.is_homelywood_manager() then
    raise exception 'not_authorized' using errcode = '42501';
  end if;
  if p_group_id is null or p_expected_category_ids is null or p_expected_product_ids is null or
     p_category_ids is null or p_product_ids is null or
     array_position(p_expected_category_ids,null) is not null or array_position(p_expected_product_ids,null) is not null or
     array_position(p_category_ids,null) is not null or array_position(p_product_ids,null) is not null then
    raise exception 'invalid_assignment_snapshot' using errcode = '22023';
  end if;

  -- Sets can be empty, so locking existing link rows alone cannot prevent
  -- phantom inserts. These locks also serialize legacy/direct link writers.
  lock table public.manager_category_addon_groups, public.manager_product_addon_groups
    in share row exclusive mode;
  select array(select category_id from public.manager_category_addon_groups
               where group_id = p_group_id order by category_id) into v_categories;
  select array(select product_id from public.manager_product_addon_groups
               where group_id = p_group_id order by product_id) into v_products;
  if v_categories <> array(select distinct id from unnest(p_expected_category_ids) as items(id) order by id) or
     v_products <> array(select distinct id from unnest(p_expected_product_ids) as items(id) order by id) then
    raise exception 'manager_conflict' using errcode = 'PT409',
      detail = jsonb_build_object('kind','addon_assignments','id',p_group_id)::text;
  end if;

  perform public.manager_set_addon_group_assignments(p_group_id,p_category_ids,p_product_ids);
end;
$function$;

revoke all on function public.manager_apply_checked_batch(text,jsonb) from public,anon;
revoke all on function public.manager_set_checked_addon_assignments(uuid,uuid[],uuid[],uuid[],uuid[]) from public,anon;
grant execute on function public.manager_apply_checked_batch(text,jsonb) to authenticated;
grant execute on function public.manager_set_checked_addon_assignments(uuid,uuid[],uuid[],uuid[],uuid[]) to authenticated;
