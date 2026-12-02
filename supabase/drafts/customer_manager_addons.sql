-- REVIEW DRAFT ONLY: not an applied migration. Source: Staging osilbdyogneeeaeaudns.
-- Group limits count total addon units per product unit. No invented Bacco codes.
-- Apply in a single transaction only after review, backup and isolated functional test.
BEGIN;
CREATE OR REPLACE FUNCTION public.submit_customer_order(p_order jsonb, p_items jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  v_order_id uuid;
  v_order_code text;
  v_idempotency_key text;
  v_order_type text;
  v_item jsonb;
  v_option jsonb;
  v_product_code integer;
  v_product_group_code integer;
  v_product_name text;
  v_base_price numeric;
  v_quantity integer;
  v_variation_code integer;
  v_variation_label text;
  v_variation_price numeric;
  v_options_total numeric;
  v_unit_price numeric;
  v_line_total numeric;
  v_client_unit_price numeric;
  v_client_line_total numeric;
  v_selected_options jsonb;
  v_normalized_items jsonb := '[]'::jsonb;
  v_normalized_options jsonb;
  v_variant_labels text[];
  v_variant_label text;
  v_seen_codes integer[];
  v_total numeric := 0;
  v_mode_allowed boolean;
  v_product_id uuid;
  v_category_id uuid;
  v_addon_id uuid;
  v_addon_group_id uuid;
  v_addon_name text;
  v_addon_price numeric;
  v_addon_quantity integer;
  v_allow_quantity boolean;
  v_seen_addons uuid[];
  v_group record;
  v_group_count integer;
begin
  if pg_catalog.jsonb_typeof(p_order) is distinct from 'object' then
    raise exception 'invalid_order_payload' using errcode = '22023';
  end if;
  if pg_catalog.jsonb_typeof(p_items) is distinct from 'array'
     or pg_catalog.jsonb_array_length(p_items) < 1
     or pg_catalog.jsonb_array_length(p_items) > 60 then
    raise exception 'invalid_order_items' using errcode = '22023';
  end if;

  v_order_type := p_order->>'order_type';
  if v_order_type not in ('takeaway', 'delivery', 'dine_in') then
    raise exception 'invalid_order_type' using errcode = '22023';
  end if;
  if nullif(pg_catalog.btrim(p_order->>'customer_name'), '') is null
     or nullif(pg_catalog.btrim(p_order->>'phone'), '') is null
     or nullif(pg_catalog.btrim(p_order->>'requested_time'), '') is null then
    raise exception 'missing_customer_or_schedule_data' using errcode = '22023';
  end if;
  if v_order_type = 'delivery'
     and nullif(pg_catalog.btrim(p_order->>'delivery_address'), '') is null then
    raise exception 'delivery_address_required' using errcode = '22023';
  end if;

  v_order_id := coalesce(nullif(p_order->>'id', '')::uuid, pg_catalog.gen_random_uuid());
  v_idempotency_key := nullif(pg_catalog.btrim(p_order->>'idempotency_key'), '');
  v_order_code := nullif(pg_catalog.btrim(p_order->>'order_code'), '');
  if v_idempotency_key is null or v_idempotency_key <> v_order_id::text then
    raise exception 'invalid_order_idempotency_key' using errcode = '22023';
  end if;
  if v_order_code is null then
    raise exception 'order_code_required' using errcode = '22023';
  end if;

  for v_item in
    select value from pg_catalog.jsonb_array_elements(p_items) as item(value)
  loop
    if pg_catalog.jsonb_typeof(v_item) is distinct from 'object' then
      raise exception 'invalid_order_item' using errcode = '22023';
    end if;

    v_product_code := nullif(v_item->>'bacco_product_code', '')::integer;
    if v_product_code is null then
      raise exception 'product_code_required' using errcode = '22023';
    end if;

    select
      p.id, p.category_id, p.bacco_group_code,
      coalesce(nullif(p.display_name, ''), p.name),
      coalesce(p.display_price, p.price),
      case v_order_type
        when 'dine_in' then coalesce(p.dine_in_override, c.dine_in_allowed)
        when 'takeaway' then coalesce(p.takeaway_override, c.takeaway_allowed)
        when 'delivery' then coalesce(p.delivery_override, c.delivery_allowed)
        else false
      end
    into v_product_id, v_category_id, v_product_group_code, v_product_name, v_base_price, v_mode_allowed
    from public.products p
    join public.categories c on c.id=p.category_id
    where p.bacco_code=v_product_code
      and p.available=true
      and c.active=true;

    if not found then
      raise exception 'product_not_published_or_found' using errcode = '22023';
    end if;
    if not coalesce(v_mode_allowed,false) then
      raise exception 'product_not_available_for_selected_mode: %', v_product_name using errcode = '22023';
    end if;

    v_quantity := nullif(v_item->>'quantity','')::integer;
    if v_quantity is null or v_quantity < 1 or v_quantity > 99 then
      raise exception 'invalid_order_item_quantity' using errcode = '22023';
    end if;

    v_selected_options := coalesce(v_item->'selected_options','[]'::jsonb);
    if pg_catalog.jsonb_typeof(v_selected_options) is distinct from 'array'
       or pg_catalog.jsonb_array_length(v_selected_options) > 40 then
      raise exception 'invalid_selected_options' using errcode = '22023';
    end if;

    v_options_total := 0;
    v_normalized_options := '[]'::jsonb;
    v_variant_labels := array[]::text[];
    v_seen_codes := array[]::integer[];
    v_seen_addons := array[]::uuid[];

    for v_option in
      select value from pg_catalog.jsonb_array_elements(v_selected_options) as opt(value)
    loop
      if pg_catalog.jsonb_typeof(v_option) is distinct from 'object' then
        raise exception 'invalid_selected_option' using errcode='22023';
      end if;
      if v_option ? 'addon_id' then
        if v_option ? 'bacco_code' then
          raise exception 'ambiguous_option_identity' using errcode='22023';
        end if;
        v_addon_id := nullif(v_option->>'addon_id','')::uuid;
        v_addon_quantity := nullif(v_option->>'quantity','')::integer;
        if v_addon_id is null or v_addon_id = any(v_seen_addons)
           or v_addon_quantity is null or v_addon_quantity not between 1 and 20 then
          raise exception 'invalid_or_duplicate_addon' using errcode='22023';
        end if;
        select a.group_id,a.name,a.price,g.allow_quantity
        into v_addon_group_id,v_addon_name,v_addon_price,v_allow_quantity
        from public.manager_addons a
        join public.manager_addon_groups g on g.id=a.group_id
        where a.id=v_addon_id and a.active=true and g.active=true
          and (exists(select 1 from public.manager_category_addon_groups l where l.category_id=v_category_id and l.group_id=g.id)
            or exists(select 1 from public.manager_product_addon_groups l where l.product_id=v_product_id and l.group_id=g.id))
          and not exists(select 1 from public.manager_product_addon_exclusions e where e.product_id=v_product_id and e.addon_id=a.id);
        if not found or (not v_allow_quantity and v_addon_quantity<>1) then
          raise exception 'addon_not_available_for_product' using errcode='22023';
        end if;
        v_seen_addons := pg_catalog.array_append(v_seen_addons,v_addon_id);
        v_options_total := v_options_total+v_addon_price*v_addon_quantity;
        v_variant_labels := pg_catalog.array_append(v_variant_labels,v_addon_name||case when v_addon_quantity>1 then ' × '||v_addon_quantity::text else '' end);
        v_normalized_options := v_normalized_options || pg_catalog.jsonb_build_array(
          pg_catalog.jsonb_build_object('addon_id',v_addon_id,'group_id',v_addon_group_id,'label',v_addon_name,'quantity',v_addon_quantity,'price_delta',v_addon_price)
        );
        continue;
      end if;
      v_variation_code := nullif(v_option->>'bacco_code','')::integer;
      if v_variation_code is null or v_variation_code = any(v_seen_codes) then
        raise exception 'invalid_or_duplicate_variation' using errcode = '22023';
      end if;

      select
        coalesce(nullif(v.short_description,''),nullif(v.description1,''),nullif(v.description2,''),nullif(v.description3,''),nullif(v.description4,''),'Opzione'),
        v.price
      into v_variation_label, v_variation_price
      from public.variations v
      where v.bacco_code=v_variation_code
        and (
          exists (
            select 1 from public.bacco_product_variations bpv
            where bpv.product_code=v_product_code
              and bpv.variation_code=v_variation_code
          )
          or exists (
            select 1 from public.bacco_group_variations bgv
            where bgv.variation_code=v_variation_code
              and (
                (v_product_group_code=2300
                  and bgv.group_code=2300
                  and v_variation_code=any(array[3502,3503,3504,3505,3506,3507,3508,3509,3512,3513,3515,3517,3518,3519,3521,3525,3527,3528,3529,3530,3531,3532,3533,3534,3535,3538,3555,3573])
                  and (v_variation_code<>3521 or v_product_code=any(array[2301,2317,2307,2308,9071,2315,9072,2314,9073,2328]))
                )
                or (v_product_group_code=2500 and bgv.group_code=any(array[3500,3600]))
                or (v_product_group_code not in (2300,2500) and bgv.group_code=v_product_group_code)
              )
          )
        );

      if not found then
        raise exception 'variation_not_available_for_product: %', v_variation_code using errcode = '22023';
      end if;

      v_seen_codes := pg_catalog.array_append(v_seen_codes,v_variation_code);
      v_options_total := v_options_total + v_variation_price;
      v_variant_labels := pg_catalog.array_append(v_variant_labels,v_variation_label);
      v_normalized_options := v_normalized_options || pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object('bacco_code',v_variation_code,'label',v_variation_label,'price_delta',v_variation_price)
      );
    end loop;

    for v_group in
      select g.id,g.required,g.min_select,g.max_select
      from public.manager_addon_groups g
      where g.active=true and (
        exists(select 1 from public.manager_category_addon_groups l where l.category_id=v_category_id and l.group_id=g.id)
        or exists(select 1 from public.manager_product_addon_groups l where l.product_id=v_product_id and l.group_id=g.id)
      )
    loop
      select coalesce(sum((o.value->>'quantity')::integer),0)::integer into v_group_count
      from pg_catalog.jsonb_array_elements(v_normalized_options) o(value)
      where o.value->>'group_id'=v_group.id::text;
      if v_group_count < greatest(v_group.min_select,case when v_group.required then 1 else 0 end)
         or (v_group.max_select is not null and v_group_count>v_group.max_select) then
        raise exception 'addon_group_selection_invalid' using errcode='22023';
      end if;
    end loop;

    v_unit_price := case when v_base_price+v_options_total<0 then 0::numeric else pg_catalog.round(v_base_price+v_options_total,2) end;
    v_line_total := pg_catalog.round(v_unit_price*v_quantity,2);
    v_client_unit_price := nullif(v_item->>'unit_price','')::numeric;
    v_client_line_total := nullif(v_item->>'line_total','')::numeric;

    if v_client_unit_price is null or pg_catalog.round(v_client_unit_price,2)<>v_unit_price
       or v_client_line_total is null or pg_catalog.round(v_client_line_total,2)<>v_line_total then
      raise exception 'order_item_price_changed: %', v_product_name using errcode = '22023';
    end if;

    v_variant_label := nullif(pg_catalog.array_to_string(v_variant_labels,' · '),'');
    v_total := v_total+v_line_total;
    v_normalized_items := v_normalized_items || pg_catalog.jsonb_build_array(
      pg_catalog.jsonb_build_object(
        'bacco_product_code',v_product_code,
        'product_name',v_product_name,
        'variant_label',v_variant_label,
        'quantity',v_quantity,
        'unit_price',v_unit_price,
        'line_total',v_line_total,
        'selected_options',v_normalized_options
      )
    );
  end loop;

  if nullif(p_order->>'total','') is null
     or pg_catalog.round((p_order->>'total')::numeric,2)<>v_total then
    raise exception 'order_total_changed' using errcode = '22023';
  end if;


  return private.insert_customer_order_atomic(
    pg_catalog.jsonb_build_object(
      'id',v_order_id,
      'idempotency_key',v_idempotency_key,
      'order_code',v_order_code,
      'order_type',v_order_type,
      'requested_time',pg_catalog.btrim(p_order->>'requested_time'),
      'customer_name',pg_catalog.btrim(p_order->>'customer_name'),
      'phone',pg_catalog.btrim(p_order->>'phone'),
      'delivery_address',case when v_order_type='delivery' then pg_catalog.btrim(p_order->>'delivery_address') else null end,
      'notes',nullif(p_order->>'notes',''),
      'payment_method',coalesce(nullif(pg_catalog.btrim(p_order->>'payment_method'),''),'Pagamento al ritiro o alla consegna'),
      'total',v_total
    ),
    v_normalized_items
  );

end;
$function$

CREATE OR REPLACE FUNCTION public.customer_manager_addon_catalog()
RETURNS jsonb
LANGUAGE sql STABLE SECURITY INVOKER SET search_path=''
AS $catalog$
 SELECT pg_catalog.jsonb_build_object(
 'version',1,
 'groups',coalesce((select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object('id',g.id,'name',g.name,'description',g.description,'required',g.required,'min_select',g.min_select,'max_select',g.max_select,'allow_quantity',g.allow_quantity,'sort_order',g.sort_order) order by g.sort_order,g.id) from public.manager_addon_groups g where g.active=true),'[]'::jsonb),
 'addons',coalesce((select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object('id',a.id,'group_id',a.group_id,'name',a.name,'description',a.description,'price',a.price,'sort_order',a.sort_order) order by a.sort_order,a.id) from public.manager_addons a join public.manager_addon_groups g on g.id=a.group_id where a.active=true and g.active=true),'[]'::jsonb),
 'category_links',coalesce((select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object('category_id',l.category_id,'group_id',l.group_id)) from public.manager_category_addon_groups l join public.manager_addon_groups g on g.id=l.group_id join public.categories c on c.id=l.category_id where g.active=true and c.active=true),'[]'::jsonb),
 'product_links',coalesce((select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object('product_id',l.product_id,'group_id',l.group_id)) from public.manager_product_addon_groups l join public.manager_addon_groups g on g.id=l.group_id join public.products p on p.id=l.product_id join public.categories c on c.id=p.category_id where g.active=true and p.available=true and c.active=true),'[]'::jsonb),
 'exclusions',coalesce((select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object('product_id',e.product_id,'addon_id',e.addon_id)) from public.manager_product_addon_exclusions e join public.manager_addons a on a.id=e.addon_id join public.manager_addon_groups g on g.id=a.group_id join public.products p on p.id=e.product_id join public.categories c on c.id=p.category_id where a.active=true and g.active=true and p.available=true and c.active=true),'[]'::jsonb)
 );
$catalog$;
REVOKE ALL ON FUNCTION public.customer_manager_addon_catalog() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.customer_manager_addon_catalog() TO anon,authenticated;

COMMIT;
