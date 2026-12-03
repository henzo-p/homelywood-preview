CREATE TABLE private.hw53_table_access (
 session_id uuid PRIMARY KEY REFERENCES public.sala_table_sessions(id),
 token uuid NOT NULL UNIQUE DEFAULT gen_random_uuid(),
 issued_by uuid NOT NULL REFERENCES public.profiles(id),
 issued_at timestamptz NOT NULL DEFAULT now()
);
-- HW53 STATEMENT --
CREATE TABLE private.hw53_dine_requests (
 id uuid PRIMARY KEY,
 session_id uuid NOT NULL REFERENCES public.sala_table_sessions(id),
 device_token uuid NOT NULL,
 customer_id uuid REFERENCES public.profiles(id),
 raw_items jsonb NOT NULL,
 quote jsonb NOT NULL,
 notes text,
 status text NOT NULL DEFAULT 'pending' CHECK(status IN ('pending','approved','rejected')),
 order_id uuid UNIQUE REFERENCES public.orders(id),
 resolved_by uuid REFERENCES public.profiles(id),
 resolved_at timestamptz,
 resolution_note text,
 assignment integer,
 created_at timestamptz NOT NULL DEFAULT now(),
 CHECK ((status='approved')=(order_id IS NOT NULL))
);
-- HW53 STATEMENT --
CREATE INDEX hw53_dine_requests_session_pending ON private.hw53_dine_requests(session_id,created_at) WHERE status='pending';
-- HW53 STATEMENT --
ALTER TABLE private.hw53_table_access ENABLE ROW LEVEL SECURITY;
-- HW53 STATEMENT --
ALTER TABLE private.hw53_dine_requests ENABLE ROW LEVEL SECURITY;
-- HW53 STATEMENT --
REVOKE ALL ON private.hw53_table_access,private.hw53_dine_requests FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_quote_dine_in(p_order jsonb, p_items jsonb)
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

-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_issue_access(p_session uuid) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE s public.sala_table_sessions; t uuid;
BEGIN
 if auth.uid() is null or not public.staff_has_operation_access('waiter','view_tables') or not public.staff_has_operation_access('waiter','create_order') then raise exception 'Sala operation denied' using errcode='42501';end if;
 select * into s from public.sala_table_sessions where id=p_session and closed_at is null for update;
 if not found then raise exception 'Session unavailable' using errcode='22023';end if;
 insert into private.hw53_table_access(session_id,issued_by) values(s.id,auth.uid()) on conflict(session_id) do nothing;
 select token into t from private.hw53_table_access where session_id=s.id;
 return t;
END $fn$;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_submit(p_access uuid,p_device uuid,p_request uuid,p_order jsonb,p_items jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE s public.sala_table_sessions; r private.hw53_dine_requests; q jsonb; sid uuid; n text;
BEGIN
 if p_access is null or p_device is null or p_request is null or p_device=p_access or p_device=p_request or p_access=p_request then raise exception 'Invalid request credentials' using errcode='22023';end if;
 if jsonb_typeof(p_order) is distinct from 'object' or p_order->>'order_type' is distinct from 'dine_in' then raise exception 'service_not_enabled' using errcode='22023';end if;
 n:=nullif(btrim(p_order->>'notes'),'');
 if length(n)>1000 or octet_length(p_items::text)>100000 then raise exception 'Request too large' using errcode='22023';end if;
 select session_id into sid from private.hw53_table_access where token=p_access;
 select * into s from public.sala_table_sessions where id=sid for update;
 if not found then raise exception 'Session unavailable' using errcode='22023';end if;
 select * into r from private.hw53_dine_requests where id=p_request;
 if found then
  if r.session_id is distinct from s.id or r.device_token is distinct from p_device or r.customer_id is distinct from auth.uid() or r.raw_items is distinct from p_items or r.notes is distinct from n or (r.quote->>'total')::numeric is distinct from (p_order->>'total')::numeric then raise exception 'Request identifier already used' using errcode='22023';end if;
  return jsonb_build_object('id',r.id,'status',r.status,'table_number',s.table_number,'total',r.quote->'total');
 end if;
 if s.closed_at is not null then raise exception 'Session closed' using errcode='22023';end if;
 if exists(select 1 from public.sala_payments where session_id=s.id) then raise exception 'Payment already registered: contact Sala' using errcode='22023';end if;
 if (select count(*) from private.hw53_dine_requests where session_id=s.id and status='pending')>=20 then raise exception 'Too many pending requests' using errcode='22023';end if;
 q:=private.hw53_quote_dine_in(p_order,p_items);
 insert into private.hw53_dine_requests(id,session_id,device_token,customer_id,raw_items,quote,notes) values(p_request,s.id,p_device,auth.uid(),p_items,q,n);
 return jsonb_build_object('id',p_request,'status','pending','table_number',s.table_number,'total',q->'total');
END $fn$;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_request_status(p_request uuid,p_device uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE r private.hw53_dine_requests; st text; t text;
BEGIN
 select * into r from private.hw53_dine_requests where id=p_request and device_token=p_device and customer_id is not distinct from auth.uid();
 if not found then raise exception 'Request unavailable' using errcode='42501';end if;
 select status into st from public.orders where id=r.order_id;
 select table_number into t from public.sala_table_sessions where id=r.session_id;
 return jsonb_build_object('id',r.id,'status',r.status,'preparation_status',st,'table_number',t,'total',r.quote->'total','resolution_note',r.resolution_note);
END $fn$;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_inbox(p_session uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE result jsonb;
BEGIN
 if auth.uid() is null or not public.staff_has_operation_access('waiter','view_tables') then raise exception 'Sala operation denied' using errcode='42501';end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',r.id,'session_id',r.session_id,'table_number',s.table_number,'created_at',r.created_at,'notes',r.notes,'quote',r.quote) order by r.created_at),'[]'::jsonb) into result
 from private.hw53_dine_requests r join public.sala_table_sessions s on s.id=r.session_id
 where r.status='pending' and s.closed_at is null and (p_session is null or s.id=p_session);
 return result;
END $fn$;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_resolve(p_request uuid,p_revision bigint,p_action text,p_person integer,p_reason text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE r private.hw53_dine_requests; s public.sala_table_sessions; sid uuid; oid uuid; iid uuid; q jsonb; item jsonb; reason text;
BEGIN
 if auth.uid() is null or not public.staff_has_operation_access('waiter','view_tables') or not public.staff_has_operation_access('waiter','create_order') then raise exception 'Sala operation denied' using errcode='42501';end if;
 if p_action not in ('approved','rejected') or p_action is null then raise exception 'Invalid action' using errcode='22023';end if;
 reason:=nullif(btrim(p_reason),'');
 if length(reason)>500 or (p_action='rejected' and reason is null) then raise exception 'Invalid reason' using errcode='22023';end if;
 select session_id into sid from private.hw53_dine_requests where id=p_request;
 select * into s from public.sala_table_sessions where id=sid for update;
 if not found then raise exception 'Session unavailable' using errcode='22023';end if;
 select * into r from private.hw53_dine_requests where id=p_request for update;
 if not found then raise exception 'Request unavailable' using errcode='22023';end if;
 if r.status<>'pending' then
  if r.status is distinct from p_action or r.assignment is distinct from p_person or r.resolution_note is distinct from reason then raise exception 'Request already resolved differently' using errcode='22023';end if;
  return jsonb_build_object('id',r.id,'status',r.status,'order_id',r.order_id);
 end if;
 if s.closed_at is not null or s.revision is distinct from p_revision then raise exception 'Session changed' using errcode='40001';end if;
 if p_action='rejected' then
  if p_person is not null then raise exception 'Invalid rejection assignment' using errcode='22023';end if;
  update private.hw53_dine_requests set status='rejected',resolved_by=auth.uid(),resolved_at=now(),resolution_note=reason where id=r.id;
  return jsonb_build_object('id',r.id,'status','rejected');
 end if;
 if p_person is null or p_person<0 or p_person>s.covers then raise exception 'Invalid person' using errcode='22023';end if;
 if exists(select 1 from public.sala_payments where session_id=s.id) then raise exception 'Payment already registered' using errcode='22023';end if;
 q:=private.hw53_quote_dine_in(jsonb_build_object('order_type','dine_in','total',r.quote->'total'),r.raw_items);
 if q is distinct from r.quote then raise exception 'Price or product changed: reject and request a new order' using errcode='22023';end if;
 insert into public.orders(order_type,table_number,customer_id,notes,status,payment_status,subtotal,cover_charge,total,assigned_waiter)
 values('dine_in',s.table_number,r.customer_id,r.notes,'received','unpaid',(q->>'total')::numeric,0,(q->>'total')::numeric,auth.uid()) returning id into oid;
 insert into public.sala_session_orders(order_id,session_id) values(oid,s.id);
 for item in select value from jsonb_array_elements(q->'items') loop
  insert into public.order_items(order_id,product_id,product_name,quantity,unit_price,selected_options,line_total)
  values(oid,(item->>'product_id')::uuid,item->>'catalog_name',(item->>'quantity')::int,(item->>'base_price')::numeric,item->'selected_options',(item->>'line_total')::numeric) returning id into iid;
  insert into public.sala_item_assignments(order_item_id,session_id,person_number,assigned_by) values(iid,s.id,p_person,auth.uid());
 end loop;
 insert into public.order_events(order_id,actor_id,event_type,details) values(oid,auth.uid(),'sent_to_kitchen',jsonb_build_object('source','customer_approved','request_id',r.id,'session_id',s.id,'person',p_person));
 update private.hw53_dine_requests set status='approved',order_id=oid,resolved_by=auth.uid(),resolved_at=now(),resolution_note=reason,assignment=p_person where id=r.id;
 return jsonb_build_object('id',r.id,'status','approved','order_id',oid);
END $fn$;
-- HW53 STATEMENT --
CREATE FUNCTION public.hw53_issue_access(p_session uuid) RETURNS uuid LANGUAGE sql SET search_path TO '' AS $fn$ select private.hw53_issue_access(p_session) $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_issue_access(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION private.hw53_issue_access(uuid) TO authenticated;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION public.hw53_issue_access(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION public.hw53_issue_access(uuid) TO authenticated;
-- HW53 STATEMENT --
CREATE FUNCTION public.hw53_submit(p_access uuid,p_device uuid,p_request uuid,p_order jsonb,p_items jsonb) RETURNS jsonb LANGUAGE sql SET search_path TO '' AS $fn$ select private.hw53_submit(p_access,p_device,p_request,p_order,p_items) $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_submit(uuid,uuid,uuid,jsonb,jsonb) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION private.hw53_submit(uuid,uuid,uuid,jsonb,jsonb) TO authenticated,anon;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION public.hw53_submit(uuid,uuid,uuid,jsonb,jsonb) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION public.hw53_submit(uuid,uuid,uuid,jsonb,jsonb) TO authenticated,anon;
-- HW53 STATEMENT --
CREATE FUNCTION public.hw53_request_status(p_request uuid,p_device uuid) RETURNS jsonb LANGUAGE sql SET search_path TO '' AS $fn$ select private.hw53_request_status(p_request,p_device) $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_request_status(uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION private.hw53_request_status(uuid,uuid) TO authenticated,anon;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION public.hw53_request_status(uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION public.hw53_request_status(uuid,uuid) TO authenticated,anon;
-- HW53 STATEMENT --
CREATE FUNCTION public.hw53_inbox(p_session uuid) RETURNS jsonb LANGUAGE sql SET search_path TO '' AS $fn$ select private.hw53_inbox(p_session) $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_inbox(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION private.hw53_inbox(uuid) TO authenticated;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION public.hw53_inbox(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION public.hw53_inbox(uuid) TO authenticated;
-- HW53 STATEMENT --
CREATE FUNCTION public.hw53_resolve(p_request uuid,p_revision bigint,p_action text,p_person integer,p_reason text) RETURNS jsonb LANGUAGE sql SET search_path TO '' AS $fn$ select private.hw53_resolve(p_request,p_revision,p_action,p_person,p_reason) $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_resolve(uuid,bigint,text,integer,text) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION private.hw53_resolve(uuid,bigint,text,integer,text) TO authenticated;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION public.hw53_resolve(uuid,bigint,text,integer,text) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION public.hw53_resolve(uuid,bigint,text,integer,text) TO authenticated;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_quote_dine_in(jsonb,jsonb) FROM PUBLIC,anon,authenticated,service_role;
