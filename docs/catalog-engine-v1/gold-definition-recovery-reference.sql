-- EMERGENCY DEFINITION REFERENCE ONLY. NOT AN AUTOMATIC ROLLBACK.
-- Use only after approval and after a new review of any catalog changes, new categories,
-- orders and payments since release. Restoring GOLD routing after new categories were used
-- may disable orders for those categories; never drop the candidate schema or order data.
-- GOLD definitions captured read-only before release; keep as reference for controlled recovery.
BEGIN;
CREATE OR REPLACE FUNCTION private.hw53_allowed_options(p_code integer, p_group integer)
 RETURNS TABLE(bacco_code integer, label text, price numeric)
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 select v.bacco_code,btrim(coalesce(nullif(v.short_description,''),nullif(v.description1,''),nullif(v.description2,''))),v.price
 from public.variations v
 where p_code not in (9054,2215,2216,2217) and v.price is not null and v.bacco_code not in (3588,3638)
 and nullif(btrim(coalesce(nullif(v.short_description,''),nullif(v.description1,''),nullif(v.description2,''))), '') is not null
 and (exists(select 1 from public.bacco_product_variations d where d.product_code=p_code and d.variation_code=v.bacco_code)
 or exists(select 1 from public.bacco_group_variations g where g.variation_code=v.bacco_code and
 ((p_group=2300 and g.group_code=2300 and v.bacco_code=any(array[3502,3503,3504,3505,3506,3507,3508,3509,3512,3513,3515,3517,3518,3519,3521,3525,3527,3528,3529,3530,3531,3532,3533,3534,3535,3538,3555,3573]))
 or (p_group=2500 and g.group_code in (2500,3500,3600))
 or (p_group not in (2300,2500) and g.group_code=p_group))))
 and not(coalesce(p_group=2300,false) and v.bacco_code=3521 and p_code<>all(array[2301,2317,2307,2308,9071,2315,9072,2314,9073,2328]))
 order by v.bacco_code
$function$
;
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

    if v_product_code in (9054,2215,2216,2217) then raise exception 'wings_size_mapping_unverified' using errcode='22023';end if;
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

      select opt.label,opt.price into v_variation_label,v_variation_price
      from private.hw53_allowed_options(v_product_code,v_product_group_code) opt
      join public.variations v on v.bacco_code=opt.bacco_code
      where opt.bacco_code=v_variation_code for share of v;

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
$function$
;
CREATE OR REPLACE FUNCTION private.hw53_snapshot_department()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE o public.orders; category_code integer; dest text;
BEGIN
 SELECT * INTO o FROM public.orders WHERE id=NEW.order_id;
 IF o.order_type IS DISTINCT FROM 'dine_in' THEN RETURN NEW; END IF;
 IF o.status IS DISTINCT FROM 'received' OR NOT EXISTS(
  SELECT 1 FROM public.sala_session_orders so JOIN public.sala_table_sessions s ON s.id=so.session_id
  WHERE so.order_id=NEW.order_id AND s.closed_at IS NULL
 ) THEN RAISE EXCEPTION 'Routing requires new order in open table session' USING errcode='22023'; END IF;
 IF NEW.quick_kind IS NOT NULL THEN
  category_code:=CASE NEW.quick_kind WHEN 'shot' THEN 2000 WHEN 'drink' THEN 1950 WHEN 'beer' THEN 1600 END;
 ELSE
  SELECT c.bacco_code INTO category_code FROM public.products p JOIN public.categories c ON c.id=p.category_id WHERE p.id=NEW.product_id;
 END IF;
 dest:=private.hw53_department_for_group(category_code);
 IF dest IS NULL THEN RAISE EXCEPTION 'Product department missing: review catalog' USING errcode='22023'; END IF;
 INSERT INTO private.hw53_item_departments(order_item_id,order_id,category_code,department)
 VALUES(NEW.id,NEW.order_id,category_code,dest);
 INSERT INTO private.hw53_department_progress(order_id,department) VALUES(NEW.order_id,dest)
 ON CONFLICT(order_id,department) DO NOTHING;
 RETURN NEW;
END $function$
;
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
  where p.id=p_product_id and p.available=true and coalesce(p.dine_in_override,c.dine_in_allowed) and p.bacco_code not in (9054,2215,2216,2217);
  if not found then
    raise exception 'Product unavailable or not found' using errcode='22023';
  end if;

  return query select v.bacco_code,v.label,v.price from private.hw53_allowed_options(v_product.bacco_code,v_product.bacco_group_code) v order by v.label,v.bacco_code;
end;
$function$
;
REVOKE ALL ON FUNCTION private.hw53_allowed_options(integer,integer) FROM public,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION private.hw53_quote_dine_in(jsonb,jsonb) FROM public,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION private.hw53_snapshot_department() FROM public,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.get_staff_product_variations(uuid) FROM public,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.get_staff_product_variations(uuid) TO authenticated,service_role;
-- A real recovery also needs a fresh review of new manager write API grants and overlays.
ROLLBACK; -- deliberate default; never change to COMMIT without approved recovery review
