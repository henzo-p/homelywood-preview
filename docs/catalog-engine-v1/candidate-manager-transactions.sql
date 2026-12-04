-- CANDIDATE ONLY, NOT AN AUTOMATIC MIGRATION.
-- Requires candidate-foundation.sql on an isolated database.
-- Do not apply on osilbdyogneeeaeaudns (production).
begin;

-- Keep the role check in the privileged boundary, not just the UI.
create function public.hw_catalog_v1_manager_snapshot()
returns jsonb language plpgsql stable security definer set search_path=''
as $$
begin
 if auth.uid() is null or not public.is_homelywood_manager() then
  raise exception 'Accesso Manager richiesto' using errcode='42501';
 end if;
 return jsonb_build_object(
 'revision',(select version from hw_catalog_candidate.revision where id=true),
 'products',(select coalesce(jsonb_agg(to_jsonb(p) order by p.bacco_code),'[]'::jsonb) from public.products p),
 'categories',(select coalesce(jsonb_agg(to_jsonb(c) order by c.sort_order,c.bacco_code),'[]'::jsonb) from public.categories c),
 'variants',(select coalesce(jsonb_agg(to_jsonb(v) order by v.bacco_code),'[]'::jsonb) from public.variations v),
 'group_links',(select coalesce(jsonb_agg(to_jsonb(g) order by g.group_code,g.variation_code),'[]'::jsonb) from public.bacco_group_variations g),
 'direct_links',(select coalesce(jsonb_agg(to_jsonb(d) order by d.product_code,d.variation_code),'[]'::jsonb) from public.bacco_product_variations d),
 'category_text',(select coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) from hw_catalog_candidate.category_text t),
 'product_text',(select coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) from hw_catalog_candidate.product_text t),
 'variant_overrides',(select coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) from hw_catalog_candidate.variant_override t),
 'category_rules',(select coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) from hw_catalog_candidate.category_rule t),
 'product_rules',(select coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) from hw_catalog_candidate.product_rule t));
end $$;
revoke all on function public.hw_catalog_v1_manager_snapshot() from public, anon, authenticated;
grant execute on function public.hw_catalog_v1_manager_snapshot() to authenticated;

-- One mutation, one transaction, one revision. No publication/delete operation.
-- Product and category codes remain immutable after creation.
create function public.hw_catalog_v1_manager_apply(
 p_operation text, p_payload jsonb, p_expected_version bigint
) returns jsonb language plpgsql security definer set search_path=''
as $$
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
 when 'create_product' then array['code','category_id','source_name','price','name_it','name_en','subtitle_it','subtitle_en','description_it','description_en','allergens','local','takeaway','delivery','afterparty']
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
   insert into public.products(category_id,bacco_code,bacco_group_code,name,description,price,display_name,display_description,available,dine_in_override,takeaway_override,delivery_override,takeaway_allowed,delivery_allowed,afterparty_eligible)
   values(category_id_value,source_code,group_code_value,source_name,p_payload->>'description_it',price_value,name_it_value,p_payload->>'description_it',false,
    coalesce((p_payload->>'local')::boolean,true),coalesce((p_payload->>'takeaway')::boolean,true),coalesce((p_payload->>'delivery')::boolean,false),
    coalesce((p_payload->>'takeaway')::boolean,true),coalesce((p_payload->>'delivery')::boolean,false),coalesce((p_payload->>'afterparty')::boolean,false))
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
end $$;
revoke all on function public.hw_catalog_v1_manager_apply(text,jsonb,bigint) from public, anon, authenticated;
grant execute on function public.hw_catalog_v1_manager_apply(text,jsonb,bigint) to authenticated;
commit;
