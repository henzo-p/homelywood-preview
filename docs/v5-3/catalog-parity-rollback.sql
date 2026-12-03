CREATE OR REPLACE FUNCTION private.sala_send_assigned_order(p_session_id uuid, p_revision bigint, p_items jsonb, p_notes text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  s public.sala_table_sessions;
  p_table_number text;
  v_person integer;
  v_item_id uuid;
  v_user uuid := (select auth.uid());
  v_order_id uuid;
  v_item jsonb;
  v_option jsonb;
  v_product public.products%rowtype;
  v_variant public.variations%rowtype;
  v_total numeric(12,2) := 0;
  v_qty integer;
  v_line numeric(12,2);
  v_extra numeric(12,2);
  v_unit numeric(12,2);
  v_options jsonb;
  v_code integer;
begin
  if v_user is null then raise exception 'Authentication required' using errcode='42501'; end if;
  if not exists (
    select 1 from public.profiles p
    where p.id=v_user and p.active=true and p.role in ('waiter','cashier','manager')
  ) and not public.is_homelywood_manager() then
    raise exception 'Sala authorization required' using errcode='42501';
  end if;
  if not public.staff_has_operation_access('waiter','view_tables') or not public.staff_has_operation_access('waiter','create_order') then raise exception 'Sala operation denied' using errcode='42501';end if;
  select * into s from public.sala_table_sessions where id=p_session_id and closed_at is null for update;
  if s.id is null or s.revision<>p_revision then raise exception 'Session changed' using errcode='40001';end if;
  p_table_number:=s.table_number;
  if nullif(trim(p_table_number),'') is null or length(trim(p_table_number)) > 20 then
    raise exception 'Invalid table number' using errcode='22023';
  end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array'
     or jsonb_array_length(p_items)=0 or jsonb_array_length(p_items)>50 then
    raise exception 'Order must contain between 1 and 50 items' using errcode='22023';
  end if;

  for v_item in select value from jsonb_array_elements(p_items) loop
    v_person:=coalesce((v_item->>'person_id')::integer,0);
    if v_person<0 or v_person>s.covers then raise exception 'Invalid person';end if;
    v_qty := coalesce((v_item->>'quantity')::integer,0);
    if v_qty < 1 or v_qty > 99 then raise exception 'Invalid item quantity' using errcode='22023'; end if;
    select p.* into v_product
    from public.products p
    join public.categories c on c.id=p.category_id and c.active=true
    where p.id=(v_item->>'product_id')::uuid and p.available=true
    for share of p;
    if not found then raise exception 'Product unavailable or not found' using errcode='22023'; end if;

    if coalesce(v_item->'selected_options','[]'::jsonb) <> '[]'::jsonb
       and jsonb_typeof(v_item->'selected_options') <> 'array' then
      raise exception 'Invalid selected options' using errcode='22023';
    end if;
    if jsonb_array_length(coalesce(v_item->'selected_options','[]'::jsonb)) > 20 then
      raise exception 'Too many selected options' using errcode='22023';
    end if;
    if exists (
      select 1
      from jsonb_array_elements(coalesce(v_item->'selected_options','[]'::jsonb)) x
      group by x->>'bacco_code'
      having count(*) > 1
    ) then
      raise exception 'Duplicate selected option' using errcode='22023';
    end if;

    v_extra := 0;
    for v_option in select value from jsonb_array_elements(coalesce(v_item->'selected_options','[]'::jsonb)) loop
      v_code := (v_option->>'bacco_code')::integer;
      select v.* into v_variant
      from public.variations v
      where v.bacco_code=v_code
        and v.bacco_code not in (3506,3508)
        and (
          exists (select 1 from public.bacco_product_variations pv
                  where pv.product_code=v_product.bacco_code and pv.variation_code=v.bacco_code)
          or (
            v_product.bacco_group_code in (2200,2500,2800)
            and exists (select 1 from public.bacco_group_variations gv
                        where gv.group_code=v_product.bacco_group_code and gv.variation_code=v.bacco_code)
          )
          or (
            v.bacco_code=3521
            and v_product.bacco_code in (2301,2317,2307,2308,9071,2315,9072,2314,9073,2328)
          )
        );
      if not found then raise exception 'Selected option % is not allowed for product %',v_code,v_product.bacco_code using errcode='22023'; end if;
      v_extra := v_extra + v_variant.price;
    end loop;
    v_unit := round(v_product.price + v_extra,2);
    if v_unit < 0 then raise exception 'Selected options produce a negative item price' using errcode='22023'; end if;
    v_total := v_total + round(v_unit * v_qty,2);
  end loop;

  insert into public.orders(order_type,table_number,notes,status,payment_status,subtotal,cover_charge,total,assigned_waiter)
  values('dine_in',trim(p_table_number),nullif(trim(p_notes),''),'received','unpaid',v_total,0,v_total,v_user)
  returning id into v_order_id;
  insert into public.sala_session_orders(order_id,session_id) values(v_order_id,s.id);

  for v_item in select value from jsonb_array_elements(p_items) loop
    select * into v_product from public.products where id=(v_item->>'product_id')::uuid and available=true;
    v_qty := (v_item->>'quantity')::integer;
    v_extra := 0;
    v_options := '[]'::jsonb;
    for v_option in select value from jsonb_array_elements(coalesce(v_item->'selected_options','[]'::jsonb)) loop
      v_code := (v_option->>'bacco_code')::integer;
      select * into v_variant from public.variations where bacco_code=v_code;
      v_extra := v_extra + v_variant.price;
      v_options := v_options || jsonb_build_array(jsonb_build_object(
        'bacco_code',v_variant.bacco_code,
        'label',coalesce(nullif(v_variant.description1,''),nullif(v_variant.description2,''),'Opzione '||v_variant.bacco_code::text),
        'price',v_variant.price
      ));
    end loop;
    v_unit := round(v_product.price + v_extra,2);
    v_line := round(v_unit * v_qty,2);
    insert into public.order_items(order_id,product_id,product_name,quantity,unit_price,selected_options,notes,line_total)
    values(v_order_id,v_product.id,v_product.name,v_qty,v_product.price,v_options,
           nullif(trim(v_item->>'notes'),''),v_line) returning id into v_item_id;
    insert into public.sala_item_assignments(order_item_id,session_id,person_number,assigned_by) values(v_item_id,s.id,coalesce((v_item->>'person_id')::integer,0),v_user);
  end loop;

  insert into public.order_events(order_id,actor_id,event_type,details)
  values(v_order_id,v_user,'sent_to_kitchen',
         jsonb_build_object('table_number',trim(p_table_number),'total',v_total,'items_count',jsonb_array_length(p_items)));
  return v_order_id;
end;
$function$;
CREATE OR REPLACE FUNCTION public.get_staff_product_variations(p_product_id uuid)
 RETURNS TABLE(bacco_code integer, label text, price numeric)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_product public.products%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode='42501';
  end if;
  if not exists (
    select 1 from public.profiles p
    where p.id=auth.uid() and p.active=true
      and p.role in ('waiter','cashier','manager','kitchen')
  ) and not public.is_homelywood_manager() then
    raise exception 'Staff authorization required' using errcode='42501';
  end if;

  select p.* into v_product
  from public.products p
  join public.categories c on c.id=p.category_id and c.active=true
  where p.id=p_product_id and p.available=true;
  if not found then
    raise exception 'Product unavailable or not found' using errcode='22023';
  end if;

  return query
  select distinct v.bacco_code,
         coalesce(nullif(v.description1,''),nullif(v.description2,''), 'Opzione '||v.bacco_code::text) as label,
         v.price
  from public.variations v
  where v.bacco_code not in (3506,3508)
    and (
      exists (
        select 1 from public.bacco_product_variations pv
        where pv.product_code=v_product.bacco_code
          and pv.variation_code=v.bacco_code
      )
      or (
        v_product.bacco_group_code in (2200,2500,2800)
        and exists (
          select 1 from public.bacco_group_variations gv
          where gv.group_code=v_product.bacco_group_code
            and gv.variation_code=v.bacco_code
        )
      )
      or (
        v.bacco_code=3521
        and v_product.bacco_code in (2301,2317,2307,2308,9071,2315,9072,2314,9073,2328)
      )
    )
  order by 2,1;
end;
$function$;
CREATE OR REPLACE FUNCTION private.hw53_quote_dine_in(p_order jsonb, p_items jsonb)
 RETURNS jsonb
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
  v_product_id uuid;
  v_catalog_name text;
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
begin
  if pg_catalog.jsonb_typeof(p_order) is distinct from 'object' then
    raise exception 'invalid_order_payload' using errcode = '22023';
  end if;
  if pg_catalog.jsonb_typeof(p_items) is distinct from 'array'
     or pg_catalog.jsonb_array_length(p_items) < 1
     or pg_catalog.jsonb_array_length(p_items) > 50 then
    raise exception 'invalid_order_items' using errcode = '22023';
  end if;

  v_order_type := p_order->>'order_type';
  if v_order_type is distinct from 'dine_in' then
    raise exception 'service_not_enabled' using errcode='22023';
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
      p.id, p.name, p.bacco_group_code,
      coalesce(nullif(p.display_name, ''), p.name),
      coalesce(p.display_price, p.price),
      case v_order_type
        when 'dine_in' then coalesce(p.dine_in_override, c.dine_in_allowed)
        when 'takeaway' then coalesce(p.takeaway_override, c.takeaway_allowed)
        when 'delivery' then coalesce(p.delivery_override, c.delivery_allowed)
        else false
      end
    into v_product_id, v_catalog_name, v_product_group_code, v_product_name, v_base_price, v_mode_allowed
    from public.products p
    join public.categories c on c.id=p.category_id
    where p.bacco_code=v_product_code
      and p.available=true
      and c.active=true
    for share of p,c;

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
       or pg_catalog.jsonb_array_length(v_selected_options) > 20 then
      raise exception 'invalid_selected_options' using errcode = '22023';
    end if;

    v_options_total := 0;
    v_normalized_options := '[]'::jsonb;
    v_variant_labels := array[]::text[];
    v_seen_codes := array[]::integer[];

    for v_option in
      select value from pg_catalog.jsonb_array_elements(v_selected_options) as opt(value)
    loop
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
        pg_catalog.jsonb_build_object('bacco_code',v_variation_code,'label',v_variation_label,'price',v_variation_price)
      );
    end loop;

    if v_base_price+v_options_total<0 then raise exception 'negative_item_price' using errcode='22023';end if;
    v_unit_price := pg_catalog.round(v_base_price+v_options_total,2);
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
        'product_id',v_product_id,
        'catalog_name',v_catalog_name,
        'base_price',v_base_price,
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


  return jsonb_build_object('total',v_total,'items',v_normalized_items);
end;
$function$;
DROP FUNCTION private.hw53_allowed_options(integer,integer);
