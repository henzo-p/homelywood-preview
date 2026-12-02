create or replace function public.submit_customer_order(p_order jsonb, p_items jsonb)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_order_id uuid;
  v_inserted_id uuid;
  v_order_code text;
  v_idempotency_key text;
  v_order_type text;
  v_item jsonb;
  v_quantity integer;
  v_unit_price numeric;
  v_line_total numeric;
  v_selected_options jsonb;
  v_total numeric := 0;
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
  if v_order_type not in ('takeaway', 'delivery') then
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
    if pg_catalog.jsonb_typeof(v_item) is distinct from 'object'
       or nullif(pg_catalog.btrim(v_item->>'product_name'), '') is null then
      raise exception 'invalid_order_item' using errcode = '22023';
    end if;
    v_quantity := nullif(v_item->>'quantity', '')::integer;
    v_unit_price := nullif(v_item->>'unit_price', '')::numeric;
    v_line_total := nullif(v_item->>'line_total', '')::numeric;
    if v_quantity is null or v_quantity < 1 or v_quantity > 99
       or v_unit_price is null or v_unit_price < 0
       or v_line_total is null or v_line_total < 0 then
      raise exception 'invalid_order_item_amount' using errcode = '22023';
    end if;
    if pg_catalog.round(v_unit_price * v_quantity, 2) <> pg_catalog.round(v_line_total, 2) then
      raise exception 'order_item_total_mismatch' using errcode = '22023';
    end if;
    v_selected_options := coalesce(v_item->'selected_options', '[]'::jsonb);
    if pg_catalog.jsonb_typeof(v_selected_options) is distinct from 'array' then
      raise exception 'invalid_selected_options' using errcode = '22023';
    end if;
    v_total := v_total + v_line_total;
  end loop;

  if nullif(p_order->>'total', '') is null
     or pg_catalog.abs(v_total - (p_order->>'total')::numeric) > 0.01 then
    raise exception 'order_total_mismatch' using errcode = '22023';
  end if;

  insert into public.customer_orders (
    id, order_code, order_type, requested_time, customer_name, phone,
    delivery_address, notes, payment_method, payment_status, order_status,
    total, idempotency_key
  )
  values (
    v_order_id, v_order_code, v_order_type, pg_catalog.btrim(p_order->>'requested_time'),
    pg_catalog.btrim(p_order->>'customer_name'), pg_catalog.btrim(p_order->>'phone'),
    case when v_order_type = 'delivery' then pg_catalog.btrim(p_order->>'delivery_address') else null end,
    nullif(p_order->>'notes', ''),
    coalesce(nullif(pg_catalog.btrim(p_order->>'payment_method'), ''), 'Pagamento al ritiro o alla consegna'),
    'unpaid', 'pending', v_total, v_idempotency_key
  )
  on conflict (idempotency_key) where idempotency_key is not null do nothing
  returning id into v_inserted_id;

  -- A retry with the same idempotency key returns the original order id without duplicating its items.
  if v_inserted_id is null then
    return v_order_id;
  end if;

  for v_item in
    select value from pg_catalog.jsonb_array_elements(p_items) as item(value)
  loop
    insert into public.customer_order_items (
      order_id, product_name, variant_label, quantity, unit_price,
      line_total, bacco_product_code, selected_options
    )
    values (
      v_order_id,
      pg_catalog.btrim(v_item->>'product_name'),
      nullif(pg_catalog.btrim(v_item->>'variant_label'), ''),
      (v_item->>'quantity')::integer,
      (v_item->>'unit_price')::numeric,
      (v_item->>'line_total')::numeric,
      nullif(v_item->>'bacco_product_code', '')::integer,
      coalesce(v_item->'selected_options', '[]'::jsonb)
    );
  end loop;

  return v_order_id;
end;
$function$;

revoke all on function public.submit_customer_order(jsonb, jsonb) from public;
grant execute on function public.submit_customer_order(jsonb, jsonb) to anon, authenticated, service_role;
comment on function public.submit_customer_order(jsonb, jsonb) is
  'Atomically creates a customer order and its line items; validates totals and uses an idempotency key.';

notify pgrst, 'reload schema';
