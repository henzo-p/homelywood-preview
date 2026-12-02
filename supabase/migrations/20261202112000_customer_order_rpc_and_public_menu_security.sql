-- Customer menu availability, public catalog visibility, and atomic order validation
-- Target: staging project osilbdyogneeeaeaudns

do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname='supabase_realtime' and schemaname='public' and tablename='products'
  ) then
    alter publication supabase_realtime add table public.products;
  end if;
  if not exists (
    select 1 from pg_publication_tables
    where pubname='supabase_realtime' and schemaname='public' and tablename='categories'
  ) then
    alter publication supabase_realtime add table public.categories;
  end if;
end;
$$;

alter table public.customer_orders
  drop constraint if exists customer_orders_order_type_check;
alter table public.customer_orders
  add constraint customer_orders_order_type_check
  check (order_type = any (array['takeaway'::text, 'delivery'::text, 'dine_in'::text]));

drop policy if exists "Read products by visibility" on public.products;
drop policy if exists "Public can read published products" on public.products;
drop policy if exists "Managers can read all products" on public.products;
create policy "Public can read published products"
on public.products for select to anon, authenticated
using (
  available = true
  and exists (
    select 1 from public.categories c
    where c.id=products.category_id and c.active=true
  )
);
create policy "Managers can read all products"
on public.products for select to authenticated
using (public.is_homelywood_manager());

drop policy if exists "Read categories by visibility" on public.categories;
drop policy if exists "Public can read active categories" on public.categories;
drop policy if exists "Managers can read all categories" on public.categories;
create policy "Public can read active categories"
on public.categories for select to anon, authenticated
using (active=true);
create policy "Managers can read all categories"
on public.categories for select to authenticated
using (public.is_homelywood_manager());

CREATE OR REPLACE FUNCTION public.enforce_customer_order_item_mode_availability()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_order_type text;
  v_product_name text;
  v_mode_allowed boolean;
begin
  select co.order_type into v_order_type
  from public.customer_orders as co
  where co.id = new.order_id;

  if not found then
    raise exception 'Ordine non trovato.';
  end if;

  select p.name,
    case v_order_type
      when 'dine_in' then coalesce(p.dine_in_override, c.dine_in_allowed)
      when 'takeaway' then coalesce(p.takeaway_override, c.takeaway_allowed)
      when 'delivery' then coalesce(p.delivery_override, c.delivery_allowed)
      else false
    end
  into v_product_name, v_mode_allowed
  from public.products as p
  join public.categories as c on c.id = p.category_id
  where p.bacco_code = new.bacco_product_code
    and p.available = true
    and c.active = true;

  if not found then
    raise exception 'Il prodotto non è più pubblicato o non è disponibile nel catalogo.';
  end if;

  if not coalesce(v_mode_allowed, false) then
    raise exception 'Il prodotto "%" non è disponibile per la modalità selezionata (%).', v_product_name, v_order_type;
  end if;

  return new;
end;
$function$


drop trigger if exists trg_customer_order_item_mode_availability
  on public.customer_order_items;
create trigger trg_customer_order_item_mode_availability
before insert or update of order_id, bacco_product_code
on public.customer_order_items
for each row
execute function public.enforce_customer_order_item_mode_availability();

revoke all on function public.enforce_customer_order_item_mode_availability()
  from public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.submit_customer_order(p_order jsonb, p_items jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY INVOKER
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
      p.bacco_group_code,
      coalesce(nullif(p.display_name, ''), p.name),
      coalesce(p.display_price, p.price),
      case v_order_type
        when 'dine_in' then coalesce(p.dine_in_override, c.dine_in_allowed)
        when 'takeaway' then coalesce(p.takeaway_override, c.takeaway_allowed)
        when 'delivery' then coalesce(p.delivery_override, c.delivery_allowed)
        else false
      end
    into v_product_group_code, v_product_name, v_base_price, v_mode_allowed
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
        pg_catalog.jsonb_build_object('bacco_code',v_variation_code,'label',v_variation_label,'price_delta',v_variation_price)
      );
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

  insert into public.customer_orders (
    id, order_code, order_type, requested_time, customer_name, phone,
    delivery_address, notes, payment_method, payment_status, order_status,
    total, idempotency_key
  )
  values (
    v_order_id, v_order_code, v_order_type, pg_catalog.btrim(p_order->>'requested_time'),
    pg_catalog.btrim(p_order->>'customer_name'), pg_catalog.btrim(p_order->>'phone'),
    case when v_order_type='delivery' then pg_catalog.btrim(p_order->>'delivery_address') else null end,
    nullif(p_order->>'notes',''),
    coalesce(nullif(pg_catalog.btrim(p_order->>'payment_method'),''),'Pagamento al ritiro o alla consegna'),
    'unpaid','pending',v_total,v_idempotency_key
  )
;

  for v_item in
    select value from pg_catalog.jsonb_array_elements(v_normalized_items) as item(value)
  loop
    insert into public.customer_order_items (
      id, order_id, product_name, variant_label, quantity, unit_price,
      line_total, bacco_product_code, selected_options
    )
    values (
      pg_catalog.gen_random_uuid(),
      v_order_id,
      v_item->>'product_name',
      nullif(v_item->>'variant_label',''),
      (v_item->>'quantity')::integer,
      (v_item->>'unit_price')::numeric,
      (v_item->>'line_total')::numeric,
      (v_item->>'bacco_product_code')::integer,
      coalesce(v_item->'selected_options','[]'::jsonb)
    );
  end loop;

  return v_order_id;
end;
$function$


revoke all on function public.submit_customer_order(jsonb,jsonb) from public;
grant execute on function public.submit_customer_order(jsonb,jsonb) to anon, authenticated;CREATE OR REPLACE FUNCTION public.enforce_customer_order_item_mode_availability()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_order_type text;
  v_product_name text;
  v_mode_allowed boolean;
begin
  select co.order_type into v_order_type
  from public.customer_orders as co
  where co.id = new.order_id;

  if not found then
    raise exception 'Ordine non trovato.';
  end if;

  select p.name,
    case v_order_type
      when 'dine_in' then coalesce(p.dine_in_override, c.dine_in_allowed)
      when 'takeaway' then coalesce(p.takeaway_override, c.takeaway_allowed)
      when 'delivery' then coalesce(p.delivery_override, c.delivery_allowed)
      else false
    end
  into v_product_name, v_mode_allowed
  from public.products as p
  join public.categories as c on c.id = p.category_id
  where p.bacco_code = new.bacco_product_code
    and p.available = true
    and c.active = true;

  if not found then
    raise exception 'Il prodotto non è più pubblicato o non è disponibile nel catalogo.';
  end if;

  if not coalesce(v_mode_allowed, false) then
    raise exception 'Il prodotto "%" non è disponibile per la modalità selezionata (%).', v_product_name, v_order_type;
  end if;

  return new;
end;
$function$


drop trigger if exists trg_customer_order_item_mode_availability
  on public.customer_order_items;
create trigger trg_customer_order_item_mode_availability
before insert or update of order_id, bacco_product_code
on public.customer_order_items
for each row
execute function public.enforce_customer_order_item_mode_availability();

revoke all on function public.enforce_customer_order_item_mode_availability()
  from public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.submit_customer_order(p_order jsonb, p_items jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_order_id uuid;
  v_inserted_id uuid;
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
      p.bacco_group_code,
      coalesce(nullif(p.display_name, ''), p.name),
      coalesce(p.display_price, p.price),
      case v_order_type
        when 'dine_in' then coalesce(p.dine_in_override, c.dine_in_allowed)
        when 'takeaway' then coalesce(p.takeaway_override, c.takeaway_allowed)
        when 'delivery' then coalesce(p.delivery_override, c.delivery_allowed)
        else false
      end
    into v_product_group_code, v_product_name, v_base_price, v_mode_allowed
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
        pg_catalog.jsonb_build_object('bacco_code',v_variation_code,'label',v_variation_label,'price_delta',v_variation_price)
      );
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

  insert into public.customer_orders (
    id, order_code, order_type, requested_time, customer_name, phone,
    delivery_address, notes, payment_method, payment_status, order_status,
    total, idempotency_key
  )
  values (
    v_order_id, v_order_code, v_order_type, pg_catalog.btrim(p_order->>'requested_time'),
    pg_catalog.btrim(p_order->>'customer_name'), pg_catalog.btrim(p_order->>'phone'),
    case when v_order_type='delivery' then pg_catalog.btrim(p_order->>'delivery_address') else null end,
    nullif(p_order->>'notes',''),
    coalesce(nullif(pg_catalog.btrim(p_order->>'payment_method'),''),'Pagamento al ritiro o alla consegna'),
    'unpaid','pending',v_total,v_idempotency_key
  )
  on conflict (idempotency_key) where idempotency_key is not null do nothing
  returning id into v_inserted_id;

  if v_inserted_id is null then
    select id into v_inserted_id
    from public.customer_orders
    where idempotency_key=v_idempotency_key;
    return coalesce(v_inserted_id,v_order_id);
  end if;

  for v_item in
    select value from pg_catalog.jsonb_array_elements(v_normalized_items) as item(value)
  loop
    insert into public.customer_order_items (
      id, order_id, product_name, variant_label, quantity, unit_price,
      line_total, bacco_product_code, selected_options
    )
    values (
      pg_catalog.gen_random_uuid(),
      v_order_id,
      v_item->>'product_name',
      nullif(v_item->>'variant_label',''),
      (v_item->>'quantity')::integer,
      (v_item->>'unit_price')::numeric,
      (v_item->>'line_total')::numeric,
      (v_item->>'bacco_product_code')::integer,
      coalesce(v_item->'selected_options','[]'::jsonb)
    );
  end loop;

  return v_order_id;
end;
$function$


revoke all on function public.submit_customer_order(jsonb,jsonb) from public;
grant execute on function public.submit_customer_order(jsonb,jsonb) to anon, authenticated;


drop policy if exists "public can create customer orders" on public.customer_orders;
drop policy if exists "public can create customer order items" on public.customer_order_items;
revoke insert on public.customer_orders, public.customer_order_items from public, anon, authenticated;
CREATE OR REPLACE FUNCTION public.enforce_customer_order_item_mode_availability()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_order_type text;
  v_product_name text;
  v_mode_allowed boolean;
begin
  select co.order_type into v_order_type
  from public.customer_orders as co
  where co.id = new.order_id;

  if not found then
    raise exception 'Ordine non trovato.';
  end if;

  select p.name,
    case v_order_type
      when 'dine_in' then coalesce(p.dine_in_override, c.dine_in_allowed)
      when 'takeaway' then coalesce(p.takeaway_override, c.takeaway_allowed)
      when 'delivery' then coalesce(p.delivery_override, c.delivery_allowed)
      else false
    end
  into v_product_name, v_mode_allowed
  from public.products as p
  join public.categories as c on c.id = p.category_id
  where p.bacco_code = new.bacco_product_code
    and p.available = true
    and c.active = true;

  if not found then
    raise exception 'Il prodotto non è più pubblicato o non è disponibile nel catalogo.';
  end if;

  if not coalesce(v_mode_allowed, false) then
    raise exception 'Il prodotto "%" non è disponibile per la modalità selezionata (%).', v_product_name, v_order_type;
  end if;

  return new;
end;
$function$


drop trigger if exists trg_customer_order_item_mode_availability
  on public.customer_order_items;
create trigger trg_customer_order_item_mode_availability
before insert or update of order_id, bacco_product_code
on public.customer_order_items
for each row
execute function public.enforce_customer_order_item_mode_availability();

revoke all on function public.enforce_customer_order_item_mode_availability()
  from public, anon, authenticated;

create schema if not exists private;
revoke all on schema private from public;
grant usage on schema private to anon, authenticated;
comment on schema private is 'Internal-only functions. Do not expose this schema through the PostgREST API.';

CREATE OR REPLACE FUNCTION private.insert_customer_order_atomic(p_order jsonb, p_items jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_order_id uuid;
  v_inserted_id uuid;
  v_item jsonb;
  v_idempotency_key text;
begin
  v_order_id := (p_order->>'id')::uuid;
  v_idempotency_key := p_order->>'idempotency_key';

  insert into public.customer_orders (
    id, order_code, order_type, requested_time, customer_name, phone,
    delivery_address, notes, payment_method, payment_status, order_status,
    total, idempotency_key
  )
  values (
    v_order_id,
    p_order->>'order_code',
    p_order->>'order_type',
    p_order->>'requested_time',
    p_order->>'customer_name',
    p_order->>'phone',
    nullif(p_order->>'delivery_address',''),
    nullif(p_order->>'notes',''),
    coalesce(nullif(p_order->>'payment_method',''),'Pagamento al ritiro o alla consegna'),
    'unpaid',
    'pending',
    (p_order->>'total')::numeric,
    v_idempotency_key
  )
  on conflict (idempotency_key) where idempotency_key is not null do nothing
  returning id into v_inserted_id;

  if v_inserted_id is null then
    select id into v_inserted_id
    from public.customer_orders
    where idempotency_key=v_idempotency_key;
    return coalesce(v_inserted_id,v_order_id);
  end if;

  for v_item in
    select value from pg_catalog.jsonb_array_elements(p_items) as item(value)
  loop
    insert into public.customer_order_items (
      id, order_id, product_name, variant_label, quantity, unit_price,
      line_total, bacco_product_code, selected_options
    )
    values (
      pg_catalog.gen_random_uuid(),
      v_order_id,
      v_item->>'product_name',
      nullif(v_item->>'variant_label',''),
      (v_item->>'quantity')::integer,
      (v_item->>'unit_price')::numeric,
      (v_item->>'line_total')::numeric,
      (v_item->>'bacco_product_code')::integer,
      coalesce(v_item->'selected_options','[]'::jsonb)
    );
  end loop;

  return v_order_id;
end;
$function$


revoke all on function private.insert_customer_order_atomic(jsonb,jsonb) from public;
grant execute on function private.insert_customer_order_atomic(jsonb,jsonb) to anon, authenticated;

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
      p.bacco_group_code,
      coalesce(nullif(p.display_name, ''), p.name),
      coalesce(p.display_price, p.price),
      case v_order_type
        when 'dine_in' then coalesce(p.dine_in_override, c.dine_in_allowed)
        when 'takeaway' then coalesce(p.takeaway_override, c.takeaway_allowed)
        when 'delivery' then coalesce(p.delivery_override, c.delivery_allowed)
        else false
      end
    into v_product_group_code, v_product_name, v_base_price, v_mode_allowed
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
        pg_catalog.jsonb_build_object('bacco_code',v_variation_code,'label',v_variation_label,'price_delta',v_variation_price)
      );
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


revoke all on function public.submit_customer_order(jsonb,jsonb) from public;
grant execute on function public.submit_customer_order(jsonb,jsonb) to anon, authenticated;

drop policy if exists "public can create customer orders" on public.customer_orders;
drop policy if exists "public can create customer order items" on public.customer_order_items;
revoke insert on public.customer_orders, public.customer_order_items from public, anon, authenticated;
