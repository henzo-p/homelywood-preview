-- NULL keeps the category-derived routing of existing catalog entries.
alter table public.products add column command_destination text
  check (command_destination in ('kitchen', 'bar', 'both'));

-- Keep the existing primary snapshot and its single-destination contract.
create table private.hw53_item_secondary_departments (
  order_item_id uuid primary key references private.hw53_item_departments(order_item_id),
  department text not null check (department in ('kitchen', 'bar'))
);

create view private.hw53_item_all_departments as
  select x.order_item_id, x.order_id, x.category_code, x.department
  from private.hw53_item_departments x
  union all
  select x.order_item_id, x.order_id, x.category_code, s.department
  from private.hw53_item_departments x
  join private.hw53_item_secondary_departments s using (order_item_id);

create table private.hw56_secondary_void_acknowledgements (
  request_id uuid primary key references private.hw56_item_voids(request_id),
  actor_id uuid not null,
  acknowledged_at timestamptz not null default now()
);

alter table private.hw53_item_secondary_departments enable row level security;
alter table private.hw56_secondary_void_acknowledgements enable row level security;
revoke all on private.hw53_item_secondary_departments, private.hw53_item_all_departments,
  private.hw56_secondary_void_acknowledgements from public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.hw_catalog_v1_manager_snapshot()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 if auth.uid() is null or not public.is_homelywood_manager() then
  raise exception 'Accesso Manager richiesto' using errcode='42501';
 end if;
 return jsonb_build_object(
 'revision',(select version from hw_catalog_candidate.revision where id=true),
 'products',(select coalesce(jsonb_agg(to_jsonb(p) order by p.bacco_code),'[]'::jsonb) from public.products p),
 'categories',(select coalesce(jsonb_agg(to_jsonb(c) || jsonb_build_object('command_destination',coalesce(t.department,private.hw53_department_for_group(c.bacco_code)))
    order by c.sort_order,c.bacco_code),'[]'::jsonb) from public.categories c
    left join hw_catalog_candidate.category_text t on t.category_id=c.id),
 'variants',(select coalesce(jsonb_agg(to_jsonb(v) order by v.bacco_code),'[]'::jsonb) from public.variations v),
 'group_links',(select coalesce(jsonb_agg(to_jsonb(g) order by g.group_code,g.variation_code),'[]'::jsonb) from public.bacco_group_variations g),
 'direct_links',(select coalesce(jsonb_agg(to_jsonb(d) order by d.product_code,d.variation_code),'[]'::jsonb) from public.bacco_product_variations d),
 'category_text',(select coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) from hw_catalog_candidate.category_text t),
 'product_text',(select coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) from hw_catalog_candidate.product_text t),
 'variant_overrides',(select coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) from hw_catalog_candidate.variant_override t),
 'category_rules',(select coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) from hw_catalog_candidate.category_rule t),
 'product_rules',(select coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) from hw_catalog_candidate.product_rule t));
end $function$;

CREATE OR REPLACE FUNCTION public.hw_catalog_v1_manager_apply(p_operation text, p_payload jsonb, p_expected_version bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 actor uuid := auth.uid();
 ver bigint;
 target_id uuid;
 category_id_value uuid;
 source_code integer;
 group_code_value integer;
 price_value numeric;
 source_name text;
 name_it_value text;
 name_en_value text;
 department_value text;
 active_value boolean;
 current_product public.products%rowtype;
 current_category public.categories%rowtype;
 entry jsonb;
 rule_value text;
 option_code integer;
 before_value jsonb;
 after_value jsonb;
 target jsonb;
 allergen_values integer[];
 allowed_keys text[];
begin
 if actor is null or not public.is_homelywood_manager() then
  raise exception 'Accesso Manager richiesto' using errcode='42501';
 end if;
 if jsonb_typeof(p_payload) is distinct from 'object' or pg_column_size(p_payload)>262144 then
  raise exception 'Richiesta non valida' using errcode='22023';
 end if;
 select version into ver from hw_catalog_candidate.revision where id=true for update;
 if p_expected_version is distinct from ver then
  raise exception 'Catalogo modificato: ricarica e confronta le modifiche' using errcode='40001';
 end if;
 allowed_keys:=case p_operation
 when 'create_category' then array['code','source_name','name_it','name_en','subtitle_it','subtitle_en','description_it','description_en','department','sort_order','local','takeaway','delivery']
 when 'category_text' then array['id','name_it','name_en','subtitle_it','subtitle_en','description_it','description_en','department']
 when 'create_product' then array['code','category_id','source_name','price','name_it','name_en','subtitle_it','subtitle_en','description_it','description_en','allergens','local','takeaway','delivery','afterparty','command_destination']
 when 'product_text' then array['id','name_it','name_en','subtitle_it','subtitle_en','description_it','description_en','allergens']
 when 'create_variant' then array['code','source_name','label_it','label_en','price','active']
 when 'variant_override' then array['code','label_it','label_en','price','active']
 when 'category_rules' then array['id','rules']
 when 'product_rules' then array['id','rules']
 else null end;
 if allowed_keys is null or exists(select 1 from jsonb_object_keys(p_payload) as k(key) where not(k.key=any(allowed_keys))) then
  raise exception 'Operazione o campo non supportato' using errcode='22023';
 end if;

 -- New codes must be checked across all source namespaces. The short lock is
 -- required because existing legacy writers do not take the candidate revision lock.
 if p_operation in ('create_category','create_product','create_variant') then
  lock table public.categories,public.products,public.variations,public.bacco_group_variations,public.bacco_product_variations in share row exclusive mode;
  if jsonb_typeof(p_payload->'code') is distinct from 'number' or (p_payload->>'code') !~ '^[1-9][0-9]{0,9}$' then
   raise exception 'Codice Bacco non valido' using errcode='22023';
  end if;
  source_code:=(p_payload->>'code')::integer;
  perform hw_catalog_candidate.assert_code_free(source_code);
  source_name:=btrim(p_payload->>'source_name');
  if source_name is null or length(source_name) not between 1 and 160 then
   raise exception 'Nome Bacco obbligatorio' using errcode='22023';
  end if;
 end if;

 if p_operation in ('create_category','category_text','create_product','product_text') then
  name_it_value:=btrim(p_payload->>'name_it');
  name_en_value:=btrim(p_payload->>'name_en');
  if name_it_value is null or name_en_value is null or length(name_it_value) not between 1 and 160 or length(name_en_value) not between 1 and 160 then
   raise exception 'Completa il nome IT e EN' using errcode='22023';
  end if;
  if exists(select 1 from jsonb_each(p_payload) t where t.key in ('name_it','name_en','subtitle_it','subtitle_en','description_it','description_en') and (jsonb_typeof(t.value)<>'string' or length(t.value#>>'{}')>5000)) then
   raise exception 'Testi non validi' using errcode='22023';
  end if;
 end if;

 if p_operation in ('create_category','category_text') then
  department_value:=p_payload->>'department';
  if department_value is null or department_value not in ('kitchen','bar') then
   raise exception 'Reparto non valido' using errcode='22023';
  end if;
  if p_operation='create_category' then
   insert into public.categories(name,slug,sort_order,active,bacco_code,dine_in_allowed,takeaway_allowed,delivery_allowed)
   values(source_name,'bacco-'||source_code,coalesce((p_payload->>'sort_order')::integer,0),false,source_code,
    coalesce((p_payload->>'local')::boolean,true),coalesce((p_payload->>'takeaway')::boolean,true),coalesce((p_payload->>'delivery')::boolean,false))
   returning id into target_id;
  else
   target_id:=(p_payload->>'id')::uuid;
   select * into current_category from public.categories c where c.id=target_id;
   if not found then raise exception 'Categoria inesistente' using errcode='22023';end if;
   select to_jsonb(t) into before_value from hw_catalog_candidate.category_text t where t.category_id=target_id;
  end if;
  insert into hw_catalog_candidate.category_text(category_id,name_it,name_en,subtitle_it,subtitle_en,description_it,description_en,department)
  values(target_id,name_it_value,name_en_value,coalesce(p_payload->>'subtitle_it',''),coalesce(p_payload->>'subtitle_en',''),coalesce(p_payload->>'description_it',''),coalesce(p_payload->>'description_en',''),department_value)
  on conflict(category_id) do update set name_it=excluded.name_it,name_en=excluded.name_en,subtitle_it=excluded.subtitle_it,subtitle_en=excluded.subtitle_en,description_it=excluded.description_it,description_en=excluded.description_en,department=excluded.department;
  target:=jsonb_build_object('category_id',target_id);
  select to_jsonb(t) into after_value from hw_catalog_candidate.category_text t where t.category_id=target_id;

 elsif p_operation in ('create_product','product_text') then
  if jsonb_typeof(coalesce(p_payload->'allergens','[]'::jsonb))<>'array' then raise exception 'Allergeni non validi' using errcode='22023';end if;
  select coalesce(array_agg(distinct a.value::integer order by a.value::integer),'{}'::integer[]) into allergen_values from jsonb_array_elements_text(coalesce(p_payload->'allergens','[]'::jsonb)) a(value);
  if array_position(allergen_values,null) is not null or not(allergen_values <@ array[1,2,3,4,5,6,7,8,9,10,11,12,13,14]) then raise exception 'Allergeni non validi' using errcode='22023';end if;
  if p_operation='create_product' then
   category_id_value:=(p_payload->>'category_id')::uuid;
   select c.bacco_code into group_code_value from public.categories c where c.id=category_id_value;
   if not found or group_code_value is null then raise exception 'Categoria Bacco non valida' using errcode='22023';end if;
   if jsonb_typeof(p_payload->'price') is distinct from 'number' then raise exception 'Prezzo non valido' using errcode='22023';end if;
   price_value:=(p_payload->>'price')::numeric;
   if price_value<0 or price_value>99999.99 or price_value<>round(price_value,2) then raise exception 'Prezzo non valido' using errcode='22023';end if;
   insert into public.products(category_id,bacco_code,bacco_group_code,name,description,price,display_name,display_description,available,dine_in_override,takeaway_override,delivery_override,takeaway_allowed,delivery_allowed,afterparty_eligible,command_destination)
   values(category_id_value,source_code,group_code_value,source_name,p_payload->>'description_it',price_value,name_it_value,p_payload->>'description_it',false,
    coalesce((p_payload->>'local')::boolean,true),coalesce((p_payload->>'takeaway')::boolean,true),coalesce((p_payload->>'delivery')::boolean,false),
    coalesce((p_payload->>'takeaway')::boolean,true),coalesce((p_payload->>'delivery')::boolean,false),coalesce((p_payload->>'afterparty')::boolean,false),p_payload->>'command_destination')
   returning id into target_id;
  else
   target_id:=(p_payload->>'id')::uuid;
   if not exists(select 1 from public.products p where p.id=target_id) then raise exception 'Articolo inesistente' using errcode='22023';end if;
   select to_jsonb(t) into before_value from hw_catalog_candidate.product_text t where t.product_id=target_id;
  end if;
  insert into hw_catalog_candidate.product_text(product_id,name_it,name_en,subtitle_it,subtitle_en,description_it,description_en,allergens)
  values(target_id,name_it_value,name_en_value,coalesce(p_payload->>'subtitle_it',''),coalesce(p_payload->>'subtitle_en',''),coalesce(p_payload->>'description_it',''),coalesce(p_payload->>'description_en',''),allergen_values)
  on conflict(product_id) do update set name_it=excluded.name_it,name_en=excluded.name_en,subtitle_it=excluded.subtitle_it,subtitle_en=excluded.subtitle_en,description_it=excluded.description_it,description_en=excluded.description_en,allergens=excluded.allergens;
  target:=jsonb_build_object('product_id',target_id);
  select to_jsonb(t) into after_value from hw_catalog_candidate.product_text t where t.product_id=target_id;

 elsif p_operation in ('create_variant','variant_override') then
  if jsonb_typeof(p_payload->'code') is distinct from 'number' or (p_payload->>'code') !~ '^[1-9][0-9]{0,9}$' then raise exception 'Codice Bacco non valido' using errcode='22023';end if;
  source_code:=(p_payload->>'code')::integer;
  if jsonb_typeof(p_payload->'price') is distinct from 'number' or jsonb_typeof(p_payload->'active') is distinct from 'boolean' then raise exception 'Prezzo o stato non valido' using errcode='22023';end if;
  price_value:=(p_payload->>'price')::numeric;active_value:=(p_payload->>'active')::boolean;
  if abs(price_value)>99999.99 or price_value<>round(price_value,2) then raise exception 'Prezzo non valido' using errcode='22023';end if;
  if jsonb_typeof(p_payload->'label_it') is distinct from 'string' or jsonb_typeof(p_payload->'label_en') is distinct from 'string' or length(btrim(p_payload->>'label_it')) not between 1 and 160 or length(btrim(p_payload->>'label_en')) not between 1 and 160 then raise exception 'Completa IT e EN' using errcode='22023';end if;
  if p_operation='create_variant' then
   insert into public.variations(bacco_code,short_description,description1,price) values(source_code,source_name,source_name,price_value);
  elsif not exists(select 1 from public.variations v where v.bacco_code=source_code) then raise exception 'Variante inesistente' using errcode='22023';end if;
  select to_jsonb(t) into before_value from hw_catalog_candidate.variant_override t where t.variant_code=source_code;
  insert into hw_catalog_candidate.variant_override(variant_code,label_it,label_en,price,active)
  values(source_code,btrim(p_payload->>'label_it'),btrim(p_payload->>'label_en'),price_value,active_value)
  on conflict(variant_code) do update set label_it=excluded.label_it,label_en=excluded.label_en,price=excluded.price,active=excluded.active;
  target:=jsonb_build_object('variant_code',source_code);
  select to_jsonb(t) into after_value from hw_catalog_candidate.variant_override t where t.variant_code=source_code;

 else
  target_id:=(p_payload->>'id')::uuid;
  if jsonb_typeof(p_payload->'rules') is distinct from 'array' or jsonb_array_length(p_payload->'rules')>1000 then raise exception 'Elenco regole non valido' using errcode='22023';end if;
  if (select count(*) from jsonb_array_elements(p_payload->'rules'))<>(select count(distinct x.value->>'code') from jsonb_array_elements(p_payload->'rules') x(value)) then raise exception 'Codice duplicato nella richiesta' using errcode='22023';end if;
  if p_operation='product_rules' then
   select * into current_product from public.products p where p.id=target_id;
   if not found then raise exception 'Articolo inesistente' using errcode='22023';end if;
   target:=jsonb_build_object('product_id',target_id);
   select coalesce(jsonb_agg(to_jsonb(t) order by t.variant_code),'[]') into before_value from hw_catalog_candidate.product_rule t where t.product_id=target_id;
  else
   if not exists(select 1 from public.categories c where c.id=target_id) then raise exception 'Categoria inesistente' using errcode='22023';end if;
   target:=jsonb_build_object('category_id',target_id);
   select coalesce(jsonb_agg(to_jsonb(t) order by t.variant_code),'[]') into before_value from hw_catalog_candidate.category_rule t where t.category_id=target_id;
  end if;
  for entry in select value from jsonb_array_elements(p_payload->'rules') loop
   if jsonb_typeof(entry) is distinct from 'object' or jsonb_typeof(entry->'code') is distinct from 'number' or (entry->>'code') !~ '^[1-9][0-9]{0,9}$' or exists(select 1 from jsonb_object_keys(entry) k(key) where k.key not in ('code','rule')) then raise exception 'Regola non valida' using errcode='22023';end if;
   option_code:=(entry->>'code')::integer;rule_value:=entry->>'rule';
   if rule_value is null or rule_value not in ('default','include','exclude') or not exists(select 1 from public.variations v where v.bacco_code=option_code) then raise exception 'Variante o regola non valida' using errcode='22023';end if;
   if rule_value='include' and (option_code in (3588,3638) or exists(select 1 from public.variations v where v.bacco_code=option_code and nullif(btrim(coalesce(nullif(v.short_description,''),nullif(v.description1,''),nullif(v.description2,''))),'') is null)) then raise exception 'Variante incompatibile' using errcode='22023';end if;
   if p_operation='product_rules' then
    if rule_value='include' and (current_product.bacco_code is null or current_product.bacco_code in (9054,2215,2216,2217) or (current_product.bacco_group_code=2300 and option_code=3521 and current_product.bacco_code<>all(array[2301,2317,2307,2308,9071,2315,9072,2314,9073,2328]))) then raise exception 'Variante incompatibile con articolo' using errcode='22023';end if;
    if rule_value='default' then delete from hw_catalog_candidate.product_rule t where t.product_id=target_id and t.variant_code=option_code;
    else insert into hw_catalog_candidate.product_rule(product_id,variant_code,rule) values(target_id,option_code,rule_value) on conflict(product_id,variant_code) do update set rule=excluded.rule;end if;
   else
    if rule_value='default' then delete from hw_catalog_candidate.category_rule t where t.category_id=target_id and t.variant_code=option_code;
    else insert into hw_catalog_candidate.category_rule(category_id,variant_code,rule) values(target_id,option_code,rule_value) on conflict(category_id,variant_code) do update set rule=excluded.rule;end if;
   end if;
  end loop;
  if p_operation='product_rules' then select coalesce(jsonb_agg(to_jsonb(t) order by t.variant_code),'[]') into after_value from hw_catalog_candidate.product_rule t where t.product_id=target_id;
  else select coalesce(jsonb_agg(to_jsonb(t) order by t.variant_code),'[]') into after_value from hw_catalog_candidate.category_rule t where t.category_id=target_id;end if;
 end if;

 update hw_catalog_candidate.revision set version=version+1 where id=true returning version into ver;
 insert into hw_catalog_candidate.audit(actor,version,operation,target,before_value,after_value) values(actor,ver,p_operation,target,before_value,after_value);
 return jsonb_build_object('revision',ver,'target',target,'result',after_value);
end $function$;

CREATE OR REPLACE FUNCTION public.manager_apply_checked_batch(p_kind text, p_changes jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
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
                         'dine_in_override','takeaway_override','delivery_override','afterparty_eligible','command_destination'];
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

    if p_kind = 'product' and v_patch ? 'command_destination' then
      update public.products set command_destination=v_patch->>'command_destination' where id=v_id::uuid;
      if not found then raise exception 'manager_write_denied' using errcode = '42501'; end if;
      v_patch := v_patch - 'command_destination';
    end if;
    if p_kind in ('product','addon') then
      if v_patch <> '{}'::jsonb then
        v_legacy_payload := v_legacy_payload || jsonb_build_array(v_patch || jsonb_build_object('id',v_id));
      end if;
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

  if p_kind = 'product' and v_legacy_payload <> '[]'::jsonb then return public.manager_save_product_batch(v_legacy_payload); end if;
  if p_kind = 'addon' then return public.manager_save_addon_batch(v_legacy_payload); end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION private.hw53_snapshot_department()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE o public.orders; category_code integer; dest text; secondary_dest text; configured_dest text;
BEGIN
 SELECT * INTO o FROM public.orders WHERE id=NEW.order_id;
 IF o.order_type IS DISTINCT FROM 'dine_in' THEN RETURN NEW; END IF;
 IF o.status IS DISTINCT FROM 'received' OR NOT EXISTS(
  SELECT 1 FROM public.sala_session_orders so JOIN public.sala_table_sessions s ON s.id=so.session_id
  WHERE so.order_id=NEW.order_id AND s.closed_at IS NULL
 ) THEN RAISE EXCEPTION 'Routing requires new order in open table session' USING errcode='22023'; END IF;
 IF NEW.quick_kind IS NOT NULL THEN
  category_code:=CASE NEW.quick_kind WHEN 'shot' THEN 2000 WHEN 'drink' THEN 1950 WHEN 'beer' THEN 1600 END;
  dest:=private.hw53_department_for_group(category_code);
 ELSE
  SELECT c.bacco_code,coalesce(t.department,private.hw53_department_for_group(c.bacco_code)),p.command_destination
  INTO category_code,dest,configured_dest
  FROM public.products p JOIN public.categories c ON c.id=p.category_id
  LEFT JOIN hw_catalog_candidate.category_text t ON t.category_id=c.id
  WHERE p.id=NEW.product_id;
  IF configured_dest='both' THEN
   dest:=coalesce(dest,'kitchen');
   secondary_dest:=CASE dest WHEN 'bar' THEN 'kitchen' ELSE 'bar' END;
  ELSE
   dest:=coalesce(configured_dest,dest);
  END IF;
 END IF;
 IF dest IS NULL THEN RAISE EXCEPTION 'Product department missing: review catalog' USING errcode='22023'; END IF;
 INSERT INTO private.hw53_item_departments(order_item_id,order_id,category_code,department)
 VALUES(NEW.id,NEW.order_id,category_code,dest);
 INSERT INTO private.hw53_department_progress(order_id,department) VALUES(NEW.order_id,dest)
 ON CONFLICT(order_id,department) DO NOTHING;
 IF secondary_dest IS NOT NULL THEN
  INSERT INTO private.hw53_item_secondary_departments(order_item_id,department)
  VALUES(NEW.id,secondary_dest);
  INSERT INTO private.hw53_department_progress(order_id,department) VALUES(NEW.order_id,secondary_dest)
  ON CONFLICT(order_id,department) DO NOTHING;
 END IF;
 RETURN NEW;
END $function$;

CREATE OR REPLACE FUNCTION private.hw53_department_queue(p_department text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE result jsonb;
BEGIN
 IF NOT private.hw53_department_allowed(p_department,'view_orders') THEN RAISE EXCEPTION 'Department not authorized' USING errcode='42501'; END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object(
 'id',o.id,'order_number',o.order_number,'table_number',o.table_number,'order_type',o.order_type,
 'status',d.status,'revision',d.revision,'created_at',o.created_at,'notes',o.notes,
 'items',(SELECT jsonb_agg(jsonb_build_object('product_name',i.product_name,'quantity',i.effective_quantity,'selected_options',i.selected_options,'notes',i.notes,
 'item_id',i.id,'original_quantity',i.quantity,'voided_quantity',i.voided_quantity,
 'void_history',coalesce((select dl.void_history from private.hw56_effective_department_lines dl where dl.order_item_id=i.id and dl.department=p_department),'[]'::jsonb)) ORDER BY i.created_at,i.id)
 FROM private.hw53_item_all_departments x JOIN private.hw56_effective_items i ON i.id=x.order_item_id
 WHERE x.order_id=o.id AND x.department=p_department)
 ) ORDER BY o.created_at DESC,o.id),'[]'::jsonb) INTO result
 FROM private.hw53_department_progress d JOIN public.orders o ON o.id=d.order_id
 JOIN public.sala_session_orders so ON so.order_id=o.id JOIN public.sala_table_sessions s ON s.id=so.session_id
 WHERE d.department=p_department AND d.status<>'voided' AND o.order_type='dine_in' AND o.status IN ('received','accepted','preparing','ready') AND s.closed_at IS NULL;
 RETURN result;
END $function$;

create or replace view private.hw56_effective_department_lines as
SELECT so.session_id,
    o.id AS order_id,
    d.department,
    d.revision,
    d.status AS department_status,
    i.id AS order_item_id,
    i.product_name,
    i.quantity AS original_quantity,
    i.voided_quantity,
    i.effective_quantity,
    i.selected_options,
    i.notes,
    COALESCE(( SELECT jsonb_agg(jsonb_build_object('request_id', v.request_id, 'quantity', v.quantity, 'reason', v.reason, 'reason_note', v.reason_note, 'created_at', v.created_at) ORDER BY v.created_at, v.request_id) AS jsonb_agg
           FROM private.hw56_item_voids v
          WHERE (v.order_item_id = i.id)), '[]'::jsonb) AS void_history
   FROM ((((sala_session_orders so
     JOIN orders o ON ((o.id = so.order_id)))
     JOIN private.hw56_effective_items i ON ((i.order_id = o.id)))
     JOIN private.hw53_item_all_departments x ON (((x.order_item_id = i.id) AND (x.order_id = o.id))))
     JOIN private.hw53_department_progress d ON (((d.order_id = o.id) AND (d.department = x.department))))
  WHERE (o.status <> 'cancelled'::text);;

create or replace view private.hw56_void_notices as
 select v.request_id, v.session_id, i.order_id, o.order_number, o.table_number,
        x.department, i.id as item_id, i.product_name, v.quantity as void_quantity,
        v.reason, v.reason_note, v.created_at, v.actor_id,
        coalesce(a.actor_id, sa.actor_id) as acknowledged_by,
        coalesce(a.acknowledged_at, sa.acknowledged_at) as acknowledged_at
 from private.hw56_item_voids v
 join public.order_items i on i.id=v.order_item_id
 join public.orders o on o.id=i.order_id
 join private.hw53_item_all_departments x on x.order_item_id=i.id and x.order_id=i.order_id
 join private.hw53_item_departments primary_route on primary_route.order_item_id=i.id
 left join private.hw56_void_acknowledgements a on a.request_id=v.request_id and x.department=primary_route.department
 left join private.hw56_secondary_void_acknowledgements sa on sa.request_id=v.request_id and x.department<>primary_route.department;

CREATE OR REPLACE FUNCTION private.hw56_validate_void(p_session uuid, p_item uuid, p_revision bigint, p_expected_remaining bigint, p_department_revision bigint, p_qty integer, p_reason text, p_note text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare s public.sala_table_sessions; o public.orders; i public.order_items;
 d private.hw53_department_progress; v_qty bigint; v_amount numeric; bill jsonb; quote jsonb; historical_unit numeric; projected private.hw56_session_projection;
begin
 if auth.uid() is null or not coalesce(public.staff_has_operation_access('waiter','view_tables'),false)
 or not coalesce(public.staff_has_operation_access('waiter','edit_order'),false)
 then raise exception 'Permission denied' using errcode='42501';end if;
 if p_session is null or p_item is null or p_revision is null or p_expected_remaining is null
 or p_department_revision is null or p_qty is null or p_qty<=0
 or p_reason is null or p_reason not in ('customer_changed_mind','order_error','unavailable','preparation_error','other')
 or char_length(coalesce(p_note,''))>500 or (p_reason='other' and nullif(btrim(p_note),'') is null)
 then raise exception 'Invalid void request' using errcode='22023';end if;
 select * into s from public.sala_table_sessions where id=p_session for update;
 if not found or s.closed_at is not null then raise exception 'Session unavailable' using errcode='22023';end if;
 if s.revision is distinct from p_revision then raise exception 'Session changed; refresh' using errcode='40001';end if;
 perform private.hw53_assert_unfrozen(p_session);
 perform private.hw53_assert_no_roman_plan(p_session);
 if exists(select 1 from public.sala_payments where session_id=p_session)
 then raise exception 'Payment recorded: accounting adjustment required' using errcode='22023';end if;
 select ord.* into o from public.orders ord join public.sala_session_orders so on so.order_id=ord.id
 join public.order_items oi on oi.order_id=ord.id where so.session_id=p_session and oi.id=p_item for update of ord;
 if not found or o.order_type<>'dine_in' or o.payment_status<>'unpaid'
 or o.status not in ('received','accepted','preparing')
 then raise exception 'Order unavailable for rapid void' using errcode='22023';end if;
 select * into i from public.order_items where id=p_item and order_id=o.id for update;
 if not found then raise exception 'Item unavailable' using errcode='22023';end if;
 if not exists(select 1 from public.sala_item_assignments where order_item_id=p_item and session_id=p_session)
 then raise exception 'Item assignment missing' using errcode='22023';end if;
 select dp.* into d from private.hw53_department_progress dp join private.hw53_item_departments x
 on x.order_id=dp.order_id and x.department=dp.department
 where x.order_item_id=p_item and x.order_id=o.id for update of dp;
 if not found or d.status not in ('received','accepted','preparing')
 then raise exception 'Department unavailable or ready: manager review required' using errcode='22023';end if;
 if exists(select 1 from private.hw53_item_secondary_departments x
  left join private.hw53_department_progress dp on dp.order_id=o.id and dp.department=x.department
  where x.order_item_id=p_item and (dp.status is null or dp.status not in ('received','accepted','preparing')))
 then raise exception 'Department unavailable or ready: manager review required' using errcode='22023';end if;
 if d.revision is distinct from p_department_revision then raise exception 'Department changed; refresh' using errcode='40001';end if;
 select coalesce(sum(quantity),0),coalesce(sum(quantity*unit_price),0) into v_qty,v_amount
 from private.hw56_item_voids where order_item_id=p_item;
 historical_unit:=private.hw56_historical_unit(i.unit_price,i.selected_options,i.quantity,i.line_total);
 if v_amount is distinct from v_qty*historical_unit then raise exception 'Historical void amount mismatch' using errcode='22023';end if;
 if i.quantity-v_qty is distinct from p_expected_remaining then raise exception 'Item quantity changed; refresh' using errcode='40001';end if;
 bill:=private.sala_payment_summary(p_session);
 if not coalesce(not (bill->>'reconciliation_required')::boolean,false)
 or (bill->>'paid_cents')::bigint is distinct from 0::bigint
 then raise exception 'Bill reconciliation required' using errcode='22023';end if;
 select * into projected from private.hw56_session_projection where session_id=s.id;
 if not found or projected.projection_mismatch then raise exception 'Effective bill reconciliation required' using errcode='22023';end if;
 quote:=private.hw56_void_amount(i.quantity,historical_unit,i.line_total,v_qty,p_qty);
 return quote||jsonb_build_object('session_id',s.id,'order_id',o.id,'item_id',i.id,
 'department',d.department,'session_revision',s.revision,'department_revision',d.revision,
 'bill_total_cents',projected.projected_total_cents,'reason',p_reason,'reason_note',nullif(btrim(p_note),''));
end $function$;

CREATE OR REPLACE FUNCTION private.hw56_commit_void(p_request uuid, p_session uuid, p_item uuid, p_revision bigint, p_expected_remaining bigint, p_department_revision bigint, p_qty integer, p_reason text, p_note text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare payload jsonb; receipt private.hw56_void_receipts; quote jsonb;
 response jsonb; projected private.hw56_session_projection; new_revision bigint; dept_revision bigint;
begin
 if auth.uid() is null or not coalesce(public.staff_has_operation_access('waiter','view_tables'),false)
 or not coalesce(public.staff_has_operation_access('waiter','edit_order'),false)
 then raise exception 'Permission denied' using errcode='42501';end if;
 if p_request is null or p_session is null then raise exception 'Missing request identity' using errcode='22023';end if;
 payload:=jsonb_build_object('actor',auth.uid(),'session',p_session,'item',p_item,'revision',p_revision,
 'expected_remaining',p_expected_remaining,'department_revision',p_department_revision,'quantity',p_qty,'reason',p_reason,'note',nullif(btrim(p_note),''));
 -- Serialize by session before replay check; unique request ID guards cross-session collision.
 perform 1 from public.sala_table_sessions where id=p_session for update;
 if not found then raise exception 'Session unavailable' using errcode='22023';end if;
 select * into receipt from private.hw56_void_receipts where request_id=p_request;
 if found then
  if receipt.request_payload is distinct from payload then raise exception 'Request identifier already used' using errcode='22023';end if;
  return receipt.response_payload;
 end if;
 quote:=private.hw56_validate_void(p_session,p_item,p_revision,p_expected_remaining,p_department_revision,p_qty,p_reason,p_note);
 insert into private.hw56_item_voids(request_id,session_id,order_item_id,actor_id,quantity,unit_price,reason,reason_note)
 values(p_request,p_session,p_item,auth.uid(),p_qty,(quote->>'unit_cents')::numeric/100,p_reason,nullif(btrim(p_note),''));
 update public.sala_table_sessions set revision=revision+1,updated_at=now() where id=p_session returning revision into new_revision;
 update private.hw53_department_progress set revision=revision+1,updated_at=now(),actor_id=auth.uid()
 where order_id=(quote->>'order_id')::uuid and department=quote->>'department' returning revision into dept_revision;
 update private.hw53_department_progress dp set revision=dp.revision+1,updated_at=now(),actor_id=auth.uid()
 from private.hw53_item_secondary_departments x
 where x.order_item_id=p_item and dp.order_id=(quote->>'order_id')::uuid and dp.department=x.department;
 if new_revision is distinct from p_revision+1 or dept_revision is distinct from p_department_revision+1
 then raise exception 'Revision invariant failed' using errcode='40001';end if;
 select * into projected from private.hw56_session_projection where session_id=p_session;
 if not found or projected.projection_mismatch or projected.projected_total_cents is distinct from
 (quote->>'bill_total_cents')::bigint-(quote->>'void_cents')::bigint
 then raise exception 'Post-void accounting mismatch' using errcode='22023';end if;
 response:=quote||jsonb_build_object('request_id',p_request,'session_revision',new_revision,
 'department_revision',dept_revision,'bill_total_cents',projected.projected_total_cents);
 insert into private.hw56_void_receipts(request_id,request_payload,response_payload) values(p_request,payload,response);
 return response;
end $function$;

CREATE OR REPLACE FUNCTION private.hw56_ack_void_notice(p_request uuid, p_department text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare n private.hw56_void_notices; d private.hw53_department_progress; o public.orders; combined text; changed integer;
begin
 if not private.hw53_department_allowed(p_department,'view_orders')
 or not private.hw53_department_allowed(p_department,'update_order_status') then
 raise exception 'Department operation not authorized' using errcode='42501';end if;
 select * into n from private.hw56_void_notices where request_id=p_request and department=p_department;
 if not found then raise exception 'Notice unavailable' using errcode='22023';end if;
 perform 1 from public.sala_table_sessions where id=n.session_id for update;
 if not found then raise exception 'Session unavailable' using errcode='22023';end if;
 select * into o from public.orders where id=n.order_id for update;
 select * into d from private.hw53_department_progress where order_id=n.order_id and department=p_department for update;
 if o.id is null or d.order_id is null then raise exception 'Order routing unavailable' using errcode='22023';end if;
 if exists(select 1 from private.hw53_item_secondary_departments x where x.order_item_id=n.item_id and x.department=p_department) then
  insert into private.hw56_secondary_void_acknowledgements(request_id,actor_id) values(p_request,auth.uid())
  on conflict(request_id) do nothing;
 else
  insert into private.hw56_void_acknowledgements(request_id,actor_id) values(p_request,auth.uid())
  on conflict(request_id) do nothing;
 end if;
 get diagnostics changed=row_count;
 if changed=1 and d.status<>'voided' and not exists(select 1 from private.hw56_void_notices v where v.order_id=n.order_id and v.department=p_department and v.acknowledged_at is null)
 and exists(select 1 from private.hw56_effective_department_lines i where i.order_id=n.order_id and i.department=p_department)
 and not exists(select 1 from private.hw56_effective_department_lines i where i.order_id=n.order_id and i.department=p_department and i.effective_quantity<>0) then
  perform private.hw53_assert_unfrozen(n.session_id);
  perform private.hw53_assert_no_roman_plan(n.session_id);
  update private.hw53_department_progress set status='voided',revision=revision+1,actor_id=auth.uid(),updated_at=now() where order_id=n.order_id and department=p_department;
  select private.hw53_aggregate_department_state(array_agg(status)) into combined from private.hw53_department_progress where order_id=n.order_id;
  if combined is null then raise exception 'Invalid department state' using errcode='22023';end if;
  if combined='cancelled' and exists(select 1 from private.hw56_effective_items i where i.order_id=n.order_id and i.effective_quantity<>0) then raise exception 'Cannot cancel order with active items' using errcode='22023';end if;
  update public.orders set status=combined,updated_at=now() where id=n.order_id;
  update public.sala_table_sessions set revision=revision+1,updated_at=now() where id=n.session_id;
  insert into public.order_events(order_id,actor_id,event_type,details) values(n.order_id,auth.uid(),'status_changed',jsonb_build_object('department',p_department,'department_status','voided','from',o.status,'to',combined,'reason','all_department_items_voided'));
 end if;
 select * into n from private.hw56_void_notices where request_id=p_request and department=p_department;
 return jsonb_build_object('request_id',n.request_id,'acknowledged_by',n.acknowledged_by,'acknowledged_at',n.acknowledged_at);
end $function$;
