CREATE OR REPLACE FUNCTION public.create_customer_order_atomic(p_order_code text, p_order_type text, p_requested_time text, p_customer_name text, p_phone text, p_delivery_address text, p_notes text, p_payment_method text, p_total numeric, p_idempotency_key text, p_items jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_order_id uuid; v_existing_id uuid; v_item jsonb; v_sum numeric := 0;
begin
 if auth.role() <> 'service_role' then raise exception 'Server authorization required' using errcode='42501'; end if;
 if p_idempotency_key is null or length(trim(p_idempotency_key))<16 then
  raise exception 'A valid idempotency key is required' using errcode='22023'; end if;
 if p_order_type not in ('takeaway','delivery') then raise exception 'Invalid order type' using errcode='22023'; end if;
 if p_order_type='delivery' and nullif(trim(p_delivery_address),'') is null then
  raise exception 'Delivery address required' using errcode='22023'; end if;
 if p_total is null or p_total<0 or p_items is null or jsonb_typeof(p_items)<>'array'
 or jsonb_array_length(p_items)=0 then raise exception 'Invalid order payload' using errcode='22023'; end if;
 select id into v_existing_id from public.customer_orders where idempotency_key=p_idempotency_key;
 if v_existing_id is not null then return v_existing_id; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce((v_item->>'quantity')::integer,0)<=0
  or coalesce((v_item->>'unit_price')::numeric,-1)<0
  or coalesce((v_item->>'line_total')::numeric,-1)<0
  or nullif(v_item->>'product_name','') is null
  or jsonb_typeof(coalesce(v_item->'selected_options','[]'::jsonb))<>'array' then
   raise exception 'Invalid order item' using errcode='22023'; end if;
  v_sum := v_sum + (v_item->>'line_total')::numeric;
 end loop;
 if round(v_sum,2) <> round(p_total,2) then
  raise exception 'Order total does not match item totals' using errcode='22023'; end if;
 insert into public.customer_orders(order_code,order_type,requested_time,customer_name,phone,
 delivery_address,notes,payment_method,payment_status,order_status,total,idempotency_key)
 values(p_order_code,p_order_type,p_requested_time,p_customer_name,p_phone,p_delivery_address,
 p_notes,p_payment_method,'unpaid','pending',p_total,p_idempotency_key)
 returning id into v_order_id;
 for v_item in select value from jsonb_array_elements(p_items) loop
  insert into public.customer_order_items(order_id,product_name,variant_label,quantity,unit_price,
  line_total,bacco_product_code,selected_options)
  values(v_order_id,v_item->>'product_name',v_item->>'variant_label',(v_item->>'quantity')::integer,
  (v_item->>'unit_price')::numeric,(v_item->>'line_total')::numeric,
  nullif(v_item->>'bacco_product_code','')::integer,coalesce(v_item->'selected_options','[]'::jsonb));
 end loop;
 return v_order_id;
exception when unique_violation then
 select id into v_existing_id from public.customer_orders where idempotency_key=p_idempotency_key;
 if v_existing_id is not null then return v_existing_id; end if;
 raise;
end;
$function$;
CREATE OR REPLACE FUNCTION public.create_staff_table_order_atomic(p_table_number text, p_items jsonb, p_notes text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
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
  if nullif(trim(p_table_number),'') is null or length(trim(p_table_number)) > 20 then
    raise exception 'Invalid table number' using errcode='22023';
  end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array'
     or jsonb_array_length(p_items)=0 or jsonb_array_length(p_items)>50 then
    raise exception 'Order must contain between 1 and 50 items' using errcode='22023';
  end if;

  for v_item in select value from jsonb_array_elements(p_items) loop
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
           nullif(trim(v_item->>'notes'),''),v_line);
  end loop;

  insert into public.order_events(order_id,actor_id,event_type,details)
  values(v_order_id,v_user,'sent_to_kitchen',
         jsonb_build_object('table_number',trim(p_table_number),'total',v_total,'items_count',jsonb_array_length(p_items)));
  return v_order_id;
end;
$function$;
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
$function$;
CREATE OR REPLACE FUNCTION private.sala_close_table(p_session uuid, p_revision bigint)
 RETURNS sala_table_sessions
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s public.sala_table_sessions; b jsonb;
begin
if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') or not public.staff_has_operation_access('cash','close_cash') then raise exception 'Permission denied' using errcode='42501';end if;
select * into s from public.sala_table_sessions where id=p_session for update;
if s.id is null then raise exception 'Session unavailable';end if;
if s.closed_at is not null then return s;end if;
if s.revision is distinct from p_revision then raise exception 'Session changed' using errcode='40001';end if;
-- Lock order rows in the same session -> order order used by kitchen RPC.
perform o.id from public.orders o join public.sala_session_orders so on so.order_id=o.id where so.session_id=p_session order by o.id for update of o;
b:=private.sala_payment_summary(p_session);
if (b->>'reconciliation_required')::boolean or (b->>'remaining_cents')::bigint<>0 or (b->>'overpaid_cents')::bigint<>0 then raise exception 'Unsettled or inconsistent bill';end if;
if exists(select 1 from public.sala_transfer_requests where session_id=p_session and status='pending') then raise exception 'Pending responsibility transfer';end if;
if exists(select 1 from public.sala_session_orders so join public.orders o on o.id=so.order_id where so.session_id=p_session and o.status not in ('ready','completed','cancelled')) then raise exception 'Orders still in preparation';end if;
insert into public.sala_closure_audit(session_id,actor_id,bill_snapshot) values(p_session,auth.uid(),b);
update public.sala_table_sessions set closed_at=now(),updated_at=now(),revision=revision+1 where id=p_session returning * into s;
-- Complete only ready orders, preserve cancelled and already completed orders.
with finished as (
 update public.orders o set status='completed',updated_at=now()
 from public.sala_session_orders so where so.session_id=p_session and so.order_id=o.id and o.status='ready'
 returning o.id
)
insert into public.order_events(order_id,actor_id,event_type,details)
select id,auth.uid(),'status_changed',jsonb_build_object('from','ready','to','completed','reason','table_closed','session_id',p_session) from finished;
return s;
end $function$;
CREATE OR REPLACE FUNCTION private.sala_register_payment_core(p_session uuid, p_request uuid, p_amount bigint, p_method text, p_expected_total bigint, p_expected_paid bigint, p_person integer, p_roman_plan uuid)
 RETURNS sala_payments
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s public.sala_table_sessions; r public.sala_payments; b jsonb;
begin
if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') or not public.staff_has_operation_access('cash','register_payment') then raise exception 'Permission denied' using errcode='42501';end if;
if p_request is null or p_amount is null or p_amount<=0 or p_method is null or p_method not in ('cash','pos') then raise exception 'Invalid payment';end if;
select * into s from public.sala_table_sessions where id=p_session for update;
if s.id is null then raise exception 'Session unavailable';end if;
select * into r from public.sala_payments where request_id=p_request;
if r.id is not null then
if r.session_id is distinct from p_session or r.amount_cents is distinct from p_amount or r.method is distinct from p_method or r.actor_id is distinct from auth.uid() or r.person_number is distinct from p_person then raise exception 'Request identifier already used';end if;
return r;
end if;
if exists(select 1 from public.sala_roman_plans rp where rp.session_id=p_session and rp.cancelled_at is null and rp.id is distinct from p_roman_plan) then raise exception 'Active Roman plan: pay its shares';end if;
if s.closed_at is not null then raise exception 'Session closed';end if;
b:=private.sala_payment_summary(p_session);
if (b->>'reconciliation_required')::boolean or (b->>'overpaid_cents')::bigint>0 then raise exception 'Reconciliation required';end if;
if (b->>'total_cents')::bigint is distinct from p_expected_total or (b->>'paid_cents')::bigint is distinct from p_expected_paid then raise exception 'Bill changed' using errcode='40001';end if;
if not coalesce((b->>'payment_enabled')::boolean,false) then raise exception 'Payment disabled';end if;
if p_amount>(b->>'remaining_cents')::bigint then raise exception 'Amount exceeds balance';end if;
if p_person is not null then
if p_person<1 or p_person>s.covers then raise exception 'Invalid person';end if;
if not exists(select 1 from jsonb_array_elements(b->'people') x where (x->>'person')::integer=p_person and (x->>'remaining_cents')::bigint>=p_amount) then raise exception 'Amount exceeds person balance';end if;
end if;
insert into public.sala_payments(request_id,session_id,amount_cents,method,actor_id,person_number) values(p_request,p_session,p_amount,p_method,auth.uid(),p_person) returning * into r;
return r;
end $function$;
CREATE OR REPLACE FUNCTION public.staff_update_customer_order_status(p_order_id uuid, p_status text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_current text; v_allowed boolean;
begin
 if (select auth.uid()) is null or not public.staff_has_operation_access('kitchen','update_order_status') then raise exception 'Kitchen operation not authorized' using errcode='42501'; end if;
 select co.order_status into v_current from public.customer_orders co where co.id=p_order_id for update;
 if not found then raise exception 'Order not found' using errcode='P0002'; end if;
 v_allowed := case v_current when 'pending' then p_status in ('accepted','cancelled') when 'accepted' then p_status in ('preparing','cancelled') when 'preparing' then p_status in ('ready','cancelled') when 'ready' then p_status in ('out_for_delivery','delivered','cancelled') when 'out_for_delivery' then p_status='delivered' else false end;
 if not v_allowed then raise exception 'Invalid order status transition: % -> %',v_current,p_status using errcode='22023'; end if;
 update public.customer_orders set order_status=p_status where id=p_order_id;
end; $function$;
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
$function$;
DROP TRIGGER hw53_open_access ON public.sala_table_sessions;
DROP FUNCTION private.hw53_open_access_trigger();
DROP FUNCTION public.hw53_join_table(uuid);
DROP FUNCTION private.hw53_join_table(uuid);
DROP FUNCTION public.hw53_provision_qr(text);
DROP FUNCTION private.hw53_provision_qr(text);
DROP TABLE private.hw53_qr_registry;
