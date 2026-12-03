-- HOMELYWOOD V5.3 release candidate. REVIEW ONLY until cutover approval.
-- Target: existing homelywood-staging (osilbdyogneeeaeaudns).
-- Preconditions: verified backup, isolated restore rehearsal, quiesced legacy writes.
-- Run as ONE transaction via the migration runner. Do not execute individual sections.
-- The two isolated branch parity fixes are intentionally excluded: destination already has them.
SET LOCAL lock_timeout = '5s';
LOCK TABLE public.sala_table_sessions, public.orders IN ACCESS EXCLUSIVE MODE;
DO $preflight$
BEGIN
 IF EXISTS (SELECT 1 FROM public.sala_table_sessions WHERE closed_at IS NULL) THEN
   RAISE EXCEPTION 'V5.3 release aborted: open sessions exist';
 END IF;
 IF EXISTS (SELECT 1 FROM public.orders WHERE status NOT IN ('completed','cancelled')) THEN
   RAISE EXCEPTION 'V5.3 release aborted: active orders exist';
 END IF;
 IF EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='public' AND p.proname LIKE 'hw53_%') THEN
   RAISE EXCEPTION 'V5.3 release aborted: candidate RPCs already installed';
 END IF;
 IF (SELECT count(*) FROM public.products) <> 95 OR (SELECT count(*) FROM public.categories) <> 12 OR (SELECT count(*) FROM public.variations) <> 182 THEN
   RAISE EXCEPTION 'V5.3 release aborted: catalog baseline differs';
 END IF;
END;
$preflight$;

-- SECTION 1: docs/v5-3/dine-in-candidate.sql (blob 6ed98d37b2f13784b879a8440800b92f459ed5ef)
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



-- SECTION 2: docs/v5-3/qr-guards-candidate.sql (blob 9ae51d1e2c909c8dd64d3485023a6938d1e9f6d1)
CREATE TABLE private.hw53_qr_registry (
 table_number text PRIMARY KEY CHECK(table_number ~ '^[1-9][0-9]{0,3}$'),
 qr_key uuid NOT NULL UNIQUE DEFAULT gen_random_uuid(),
 created_by uuid NOT NULL REFERENCES public.profiles(id),
 created_at timestamptz NOT NULL DEFAULT now()
);
-- HW53 STATEMENT --
ALTER TABLE private.hw53_qr_registry ENABLE ROW LEVEL SECURITY;
-- HW53 STATEMENT --
REVOKE ALL ON private.hw53_qr_registry FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_provision_qr(p_table_number text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE k uuid;
BEGIN
 if auth.uid() is null or not public.is_homelywood_admin() then raise exception 'Admin required' using errcode='42501';end if;
 if p_table_number is null or p_table_number !~ '^[1-9][0-9]{0,3}$' then raise exception 'Invalid table number' using errcode='22023';end if;
 insert into private.hw53_qr_registry(table_number,created_by) values(p_table_number,auth.uid()) on conflict(table_number) do nothing;
 select qr_key into k from private.hw53_qr_registry where table_number=p_table_number;
 return k;
END $fn$;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_open_access_trigger() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
BEGIN
 if new.closed_at is null then
  insert into private.hw53_table_access(session_id,issued_by) values(new.id,new.responsible_id) on conflict(session_id) do nothing;
 end if;
 return new;
END $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_open_access_trigger() FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
CREATE TRIGGER hw53_open_access AFTER INSERT ON public.sala_table_sessions FOR EACH ROW EXECUTE FUNCTION private.hw53_open_access_trigger();
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_join_table(p_qr uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE s public.sala_table_sessions; t uuid; n text;
BEGIN
 select table_number into n from private.hw53_qr_registry where qr_key=p_qr;
 if not found then raise exception 'Table unavailable' using errcode='22023';end if;
 select * into s from public.sala_table_sessions where table_number=n and closed_at is null for update;
 if not found then raise exception 'Table unavailable' using errcode='22023';end if;
 if exists(select 1 from public.sala_payments where session_id=s.id) then raise exception 'Payment already registered: contact Sala' using errcode='22023';end if;
 select token into t from private.hw53_table_access where session_id=s.id;
 if t is null then raise exception 'Table unavailable' using errcode='22023';end if;
 return jsonb_build_object('table_number',s.table_number,'session_id',s.id,'access',t);
END $fn$;
-- HW53 STATEMENT --
CREATE FUNCTION public.hw53_provision_qr(p_table_number text) RETURNS uuid LANGUAGE sql SET search_path TO '' AS $fn$ select private.hw53_provision_qr(p_table_number) $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_provision_qr(text) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION private.hw53_provision_qr(text) TO authenticated;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION public.hw53_provision_qr(text) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION public.hw53_provision_qr(text) TO authenticated;
-- HW53 STATEMENT --
CREATE FUNCTION public.hw53_join_table(p_qr uuid) RETURNS jsonb LANGUAGE sql SET search_path TO '' AS $fn$ select private.hw53_join_table(p_qr) $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_join_table(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION private.hw53_join_table(uuid) TO authenticated,anon;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION public.hw53_join_table(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION public.hw53_join_table(uuid) TO authenticated,anon;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION public.create_customer_order_atomic(p_order_code text, p_order_type text, p_requested_time text, p_customer_name text, p_phone text, p_delivery_address text, p_notes text, p_payment_method text, p_total numeric, p_idempotency_key text, p_items jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 raise exception 'Legacy ordering disabled in MANGIA QUI' using errcode='22023';
end;
$function$;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION public.create_staff_table_order_atomic(p_table_number text, p_items jsonb, p_notes text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 raise exception 'Legacy ordering disabled in MANGIA QUI' using errcode='22023';
end;
$function$;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION private.insert_customer_order_atomic(p_order jsonb, p_items jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 raise exception 'Legacy ordering disabled in MANGIA QUI' using errcode='22023';
end;
$function$;
-- HW53 STATEMENT --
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
if exists(select 1 from private.hw53_dine_requests where session_id=p_session and status='pending') then raise exception 'Pending customer requests: resolve in Sala' using errcode='22023';end if;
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
-- HW53 STATEMENT --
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
if exists(select 1 from private.hw53_dine_requests where session_id=p_session and status='pending') then raise exception 'Pending customer requests: resolve in Sala' using errcode='22023';end if;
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
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION public.staff_update_customer_order_status(p_order_id uuid, p_status text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 raise exception 'Legacy ordering disabled in MANGIA QUI' using errcode='22023';
end;
$function$;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION public.submit_customer_order(p_order jsonb, p_items jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
 raise exception 'Legacy ordering disabled in MANGIA QUI' using errcode='22023';
end;
$function$;



-- SECTION 3: docs/v5-3/checkout-freeze-candidate.sql (blob d21990be282de3a3659626224816c8c7fc2e1348)
CREATE TABLE private.hw53_checkout_reservations (
 request_id uuid PRIMARY KEY,
 session_id uuid NOT NULL REFERENCES public.sala_table_sessions(id),
 actor_id uuid NOT NULL REFERENCES public.profiles(id),
 amount_cents bigint NOT NULL CHECK(amount_cents>0),
 method text NOT NULL CHECK(method IN ('cash','pos')),
 person_number integer,
 expected_total bigint NOT NULL,
 expected_paid bigint NOT NULL,
 state text NOT NULL DEFAULT 'reserved' CHECK(state IN ('reserved','recorded','cancelled')),
 created_at timestamptz NOT NULL DEFAULT now(),
 resolved_at timestamptz,
 resolved_by uuid REFERENCES public.profiles(id),
 resolution_note text
);
-- HW53 STATEMENT --
CREATE UNIQUE INDEX hw53_checkout_one_active ON private.hw53_checkout_reservations(session_id) WHERE state='reserved';
-- HW53 STATEMENT --
ALTER TABLE private.hw53_checkout_reservations ENABLE ROW LEVEL SECURITY;
-- HW53 STATEMENT --
REVOKE ALL ON private.hw53_checkout_reservations FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_assert_unfrozen(p_session uuid) RETURNS void
LANGUAGE plpgsql SET search_path TO '' AS $fn$
BEGIN
 IF EXISTS(select 1 from private.hw53_checkout_reservations where session_id=p_session and state='reserved') THEN raise exception 'Checkout reserved: contact cash desk' using errcode='22023';END IF;
END $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_assert_unfrozen(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_reserve_payment(p_session uuid,p_request uuid,p_amount bigint,p_method text,p_expected_total bigint,p_expected_paid bigint,p_person integer) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE s public.sala_table_sessions; r private.hw53_checkout_reservations; b jsonb;
BEGIN
 if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') or not public.staff_has_operation_access('cash','register_payment') then raise exception 'Permission denied' using errcode='42501';end if;
 if p_request is null or p_amount is null or p_amount<=0 or p_method not in ('cash','pos') or p_method is null or p_expected_total is null or p_expected_paid is null then raise exception 'Invalid payment' using errcode='22023';end if;
 select * into s from public.sala_table_sessions where id=p_session for update;
 if not found then raise exception 'Session unavailable' using errcode='22023';end if;
 select * into r from private.hw53_checkout_reservations where request_id=p_request;
 if found then
  if r.session_id is distinct from p_session or r.actor_id is distinct from auth.uid() or r.amount_cents is distinct from p_amount or r.method is distinct from p_method or r.person_number is distinct from p_person or r.expected_total is distinct from p_expected_total or r.expected_paid is distinct from p_expected_paid then raise exception 'Request identifier already used' using errcode='22023';end if;
  return jsonb_build_object('request_id',r.request_id,'state',r.state,'amount_cents',r.amount_cents);
 end if;
 if s.closed_at is not null then raise exception 'Session closed' using errcode='22023';end if;
 perform private.hw53_assert_unfrozen(p_session);
 if exists(select 1 from private.hw53_dine_requests where session_id=p_session and status='pending') then raise exception 'Pending customer requests: resolve in Sala' using errcode='22023';end if;
 if exists(select 1 from public.sala_roman_plans where session_id=p_session and cancelled_at is null) then raise exception 'Active Roman plan: manual review required' using errcode='22023';end if;
 b:=private.sala_payment_summary(p_session);
 if (b->>'reconciliation_required')::boolean or not coalesce((b->>'payment_enabled')::boolean,false) then raise exception 'Payment disabled' using errcode='22023';end if;
 if (b->>'total_cents')::bigint is distinct from p_expected_total or (b->>'paid_cents')::bigint is distinct from p_expected_paid then raise exception 'Bill changed' using errcode='40001';end if;
 if p_amount>(b->>'remaining_cents')::bigint then raise exception 'Amount exceeds balance' using errcode='22023';end if;
 if p_person is not null and (p_person<1 or p_person>s.covers or not exists(select 1 from jsonb_array_elements(b->'people') x where (x->>'person')::integer=p_person and (x->>'remaining_cents')::bigint>=p_amount)) then raise exception 'Amount exceeds person balance' using errcode='22023';end if;
 insert into private.hw53_checkout_reservations(request_id,session_id,actor_id,amount_cents,method,person_number,expected_total,expected_paid) values(p_request,p_session,auth.uid(),p_amount,p_method,p_person,p_expected_total,p_expected_paid) returning * into r;
 return jsonb_build_object('request_id',r.request_id,'state',r.state,'amount_cents',r.amount_cents);
END $fn$;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_checkout_status(p_session uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE r private.hw53_checkout_reservations;
BEGIN
 if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') then raise exception 'Permission denied' using errcode='42501';end if;
 select * into r from private.hw53_checkout_reservations where session_id=p_session and state='reserved';
 if not found then return jsonb_build_object('reserved',false);end if;
 return jsonb_build_object('reserved',true,'mine',r.actor_id=auth.uid(),'request_id',case when r.actor_id=auth.uid() or public.is_homelywood_admin() then r.request_id else null end,'amount_cents',r.amount_cents,'method',r.method,'person_number',r.person_number,'expected_total',r.expected_total,'expected_paid',r.expected_paid,'created_at',r.created_at);
END $fn$;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_cancel_reservation(p_session uuid,p_request uuid,p_reason text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE r private.hw53_checkout_reservations; reason text:=nullif(btrim(p_reason),'');
BEGIN
 if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') or not public.staff_has_operation_access('cash','register_payment') then raise exception 'Permission denied' using errcode='42501';end if;
 if reason is null or length(reason)>500 then raise exception 'Reason required' using errcode='22023';end if;
 perform 1 from public.sala_table_sessions where id=p_session for update;
 select * into r from private.hw53_checkout_reservations where request_id=p_request and session_id=p_session for update;
 if not found or (r.actor_id is distinct from auth.uid() and not public.is_homelywood_admin()) then raise exception 'Reservation unavailable' using errcode='42501';end if;
 if r.state='recorded' or exists(select 1 from public.sala_payments where request_id=p_request) then raise exception 'Payment recorded: cannot cancel' using errcode='22023';end if;
 if r.state='cancelled' then return jsonb_build_object('state','cancelled','request_id',r.request_id);end if;
 update private.hw53_checkout_reservations set state='cancelled',resolved_at=now(),resolved_by=auth.uid(),resolution_note=reason where request_id=r.request_id;
 return jsonb_build_object('state','cancelled','request_id',r.request_id);
END $fn$;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_session_freeze_trigger() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
BEGIN
 if new.covers is distinct from old.covers or new.closed_at is distinct from old.closed_at then perform private.hw53_assert_unfrozen(old.id);end if;
 return new;
END $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_session_freeze_trigger() FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
CREATE TRIGGER hw53_session_freeze BEFORE UPDATE ON public.sala_table_sessions FOR EACH ROW EXECUTE FUNCTION private.hw53_session_freeze_trigger();
-- HW53 STATEMENT --
CREATE FUNCTION public.hw53_reserve_payment(p_session uuid,p_request uuid,p_amount bigint,p_method text,p_expected_total bigint,p_expected_paid bigint,p_person integer) RETURNS jsonb LANGUAGE sql SET search_path TO '' AS $fn$ select private.hw53_reserve_payment(p_session,p_request,p_amount,p_method,p_expected_total,p_expected_paid,p_person) $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_reserve_payment(uuid,uuid,bigint,text,bigint,bigint,integer) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION private.hw53_reserve_payment(uuid,uuid,bigint,text,bigint,bigint,integer) TO authenticated;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION public.hw53_reserve_payment(uuid,uuid,bigint,text,bigint,bigint,integer) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION public.hw53_reserve_payment(uuid,uuid,bigint,text,bigint,bigint,integer) TO authenticated;
-- HW53 STATEMENT --
CREATE FUNCTION public.hw53_checkout_status(p_session uuid) RETURNS jsonb LANGUAGE sql SET search_path TO '' AS $fn$ select private.hw53_checkout_status(p_session) $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_checkout_status(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION private.hw53_checkout_status(uuid) TO authenticated;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION public.hw53_checkout_status(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION public.hw53_checkout_status(uuid) TO authenticated;
-- HW53 STATEMENT --
CREATE FUNCTION public.hw53_cancel_reservation(p_session uuid,p_request uuid,p_reason text) RETURNS jsonb LANGUAGE sql SET search_path TO '' AS $fn$ select private.hw53_cancel_reservation(p_session,p_request,p_reason) $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_cancel_reservation(uuid,uuid,text) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION private.hw53_cancel_reservation(uuid,uuid,text) TO authenticated;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION public.hw53_cancel_reservation(uuid,uuid,text) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION public.hw53_cancel_reservation(uuid,uuid,text) TO authenticated;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION private.sala_cancel_roman_plan(p_plan uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s public.sala_table_sessions; plan public.sala_roman_plans;
begin
if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') or not public.staff_has_operation_access('cash','register_payment') then raise exception 'Permission denied' using errcode='42501';end if;
select * into plan from public.sala_roman_plans where id=p_plan;
select * into s from public.sala_table_sessions where id=plan.session_id and closed_at is null for update;
if s.id is null then raise exception 'Session unavailable';end if;
perform private.hw53_assert_unfrozen(s.id);
if exists(select 1 from public.sala_roman_shares where plan_id=p_plan and payment_id is not null) then raise exception 'Paid shares: accounting adjustment required';end if;
update public.sala_roman_plans set cancelled_at=now(),cancelled_by=auth.uid() where id=p_plan and cancelled_at is null;
end $function$;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION private.sala_create_roman_plan(p_session uuid, p_people integer[], p_expected_total bigint, p_expected_paid bigint)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s public.sala_table_sessions; b jsonb; people integer[]; n integer; amount bigint; pid uuid;
begin
 if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') or not public.staff_has_operation_access('cash','register_payment') then raise exception 'Permission denied' using errcode='42501';end if;
 select * into s from public.sala_table_sessions where id=p_session and closed_at is null for update;
 if s.id is null then raise exception 'Session unavailable';end if;
perform private.hw53_assert_unfrozen(s.id);
 b:=private.sala_payment_summary(p_session);
 if not coalesce((b->>'payment_enabled')::boolean,false) then raise exception 'Payment disabled';end if;
 if (b->>'total_cents')::bigint is distinct from p_expected_total or (b->>'paid_cents')::bigint is distinct from p_expected_paid then raise exception 'Bill changed' using errcode='40001';end if;
 select array_agg(distinct x order by x) into people from unnest(p_people) x;
 n:=coalesce(cardinality(people),0);amount:=(b->>'remaining_cents')::bigint;
 if n<2 or n>60 or amount<n or exists(select 1 from unnest(people) x where x is null or x<1 or x>s.covers) then raise exception 'Invalid participants';end if;
 insert into public.sala_roman_plans(session_id,total_cents,paid_before_cents,created_by) values(p_session,amount,p_expected_paid,auth.uid()) returning id into pid;
 insert into public.sala_roman_shares(plan_id,person_number,amount_cents) select pid,x,amount/n+case when ord<=mod(amount,n) then 1 else 0 end from unnest(people) with ordinality t(x,ord);
 return pid;
end $function$;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION private.sala_guard_paid_changes()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare sid uuid;
begin
if TG_OP='DELETE' then sid:=old.session_id;else sid:=new.session_id;end if;
perform 1 from public.sala_table_sessions where id=sid for update;
perform private.hw53_assert_unfrozen(sid);
if exists(select 1 from public.sala_payments where session_id=sid) then raise exception 'Payment recorded: accounting adjustment required';end if;
if TG_OP='DELETE' then return old;else return new;end if;
end $function$;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION public.staff_update_table_order_status(p_order_id uuid, p_status text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_user uuid := (select auth.uid()); v_current text; v_session uuid; v_closed_at timestamptz;
begin
 if v_user is null or not public.staff_has_operation_access('kitchen','update_order_status') then raise exception 'Kitchen operation not authorized' using errcode='42501'; end if;
 if p_status not in ('accepted','preparing','ready','completed','cancelled') then raise exception 'Invalid status' using errcode='22023'; end if;
 -- Serialize cancellation and status changes with checkout and closure.
 select so.session_id into v_session from public.sala_session_orders so where so.order_id=p_order_id;
 if v_session is not null then
   select closed_at into v_closed_at from public.sala_table_sessions where id=v_session for update;
   if v_closed_at is not null then raise exception 'Session closed' using errcode='22023';end if;
   if p_status='cancelled' then perform private.hw53_assert_unfrozen(v_session);end if;
   if p_status='cancelled' and exists(select 1 from public.sala_payments where session_id=v_session) then
     raise exception 'Payment recorded: accounting adjustment required' using errcode='22023';
   end if;
 end if;
 select status into v_current from public.orders where id=p_order_id and order_type='dine_in' for update;
 if not found then raise exception 'Table order not found' using errcode='P0002'; end if;
 if not ((v_current='received' and p_status in ('accepted','preparing','cancelled')) or (v_current='accepted' and p_status in ('preparing','cancelled')) or (v_current='preparing' and p_status in ('ready','cancelled')) or (v_current='ready' and p_status='completed')) then raise exception 'Invalid status transition: % -> %',v_current,p_status using errcode='22023'; end if;
 update public.orders set status=p_status,updated_at=now() where id=p_order_id;
 insert into public.order_events(order_id,actor_id,event_type,details) values(p_order_id,v_user,'status_changed',jsonb_build_object('from',v_current,'to',p_status));
end; $function$;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION private.hw53_submit(p_access uuid,p_device uuid,p_request uuid,p_order jsonb,p_items jsonb) RETURNS jsonb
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
 perform private.hw53_assert_unfrozen(s.id);
 if exists(select 1 from public.sala_payments where session_id=s.id) then raise exception 'Payment already registered: contact Sala' using errcode='22023';end if;
 if (select count(*) from private.hw53_dine_requests where session_id=s.id and status='pending')>=20 then raise exception 'Too many pending requests' using errcode='22023';end if;
 q:=private.hw53_quote_dine_in(p_order,p_items);
 insert into private.hw53_dine_requests(id,session_id,device_token,customer_id,raw_items,quote,notes) values(p_request,s.id,p_device,auth.uid(),p_items,q,n);
 return jsonb_build_object('id',p_request,'status','pending','table_number',s.table_number,'total',q->'total');
END $fn$;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION private.hw53_join_table(p_qr uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE s public.sala_table_sessions; t uuid; n text;
BEGIN
 select table_number into n from private.hw53_qr_registry where qr_key=p_qr;
 if not found then raise exception 'Table unavailable' using errcode='22023';end if;
 select * into s from public.sala_table_sessions where table_number=n and closed_at is null for update;
 if not found then raise exception 'Table unavailable' using errcode='22023';end if;
 perform private.hw53_assert_unfrozen(s.id);
 if exists(select 1 from public.sala_payments where session_id=s.id) then raise exception 'Payment already registered: contact Sala' using errcode='22023';end if;
 select token into t from private.hw53_table_access where session_id=s.id;
 if t is null then raise exception 'Table unavailable' using errcode='22023';end if;
 return jsonb_build_object('table_number',s.table_number,'session_id',s.id,'access',t);
END $fn$;
-- HW53 STATEMENT --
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
if exists(select 1 from private.hw53_dine_requests where session_id=p_session and status='pending') then raise exception 'Pending customer requests: resolve in Sala' using errcode='22023';end if;
perform private.hw53_assert_unfrozen(p_session);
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
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION private.sala_register_payment_core(p_session uuid, p_request uuid, p_amount bigint, p_method text, p_expected_total bigint, p_expected_paid bigint, p_person integer, p_roman_plan uuid)
 RETURNS sala_payments
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s public.sala_table_sessions; r public.sala_payments; b jsonb; reservation private.hw53_checkout_reservations;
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
if exists(select 1 from private.hw53_dine_requests where session_id=p_session and status='pending') then raise exception 'Pending customer requests: resolve in Sala' using errcode='22023';end if;
select * into reservation from private.hw53_checkout_reservations where request_id=p_request and state='reserved' for update;
if not found or reservation.session_id is distinct from p_session or reservation.actor_id is distinct from auth.uid() or reservation.amount_cents is distinct from p_amount or reservation.method is distinct from p_method or reservation.person_number is distinct from p_person or reservation.expected_total is distinct from p_expected_total or reservation.expected_paid is distinct from p_expected_paid or p_roman_plan is not null then raise exception 'Matching checkout reservation required' using errcode='22023';end if;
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
update private.hw53_checkout_reservations set state='recorded',resolved_at=now(),resolved_by=auth.uid() where request_id=p_request;
return r;
end $function$;



-- SECTION 4: docs/v5-3/cash-detail-candidate.sql (blob 32c0ea2c555f5c49e4e2b4e6f5b31dd82fe8294b)
CREATE FUNCTION private.hw53_cash_detail(p_session uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE b jsonb; lines jsonb; line_cents bigint;
BEGIN
 if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') then raise exception 'Permission denied' using errcode='42501';end if;
 b:=private.sala_payment_summary(p_session);
 SELECT coalesce(jsonb_agg(jsonb_build_object(
 'order_number',o.order_number,'product_name',i.product_name,'bacco_code',p.bacco_code,
 'quantity',i.quantity,'base_cents',round(i.unit_price*100)::bigint,'line_cents',round(i.line_total*100)::bigint,
 'options',i.selected_options,'notes',i.notes,'person',a.person_number,'shared_people',a.shared_people
 ) ORDER BY o.order_number,i.created_at,i.id),'[]'::jsonb),coalesce(sum(round(i.line_total*100)::bigint),0)
 INTO lines,line_cents
 FROM public.sala_session_orders so JOIN public.orders o ON o.id=so.order_id
 JOIN public.order_items i ON i.order_id=o.id LEFT JOIN public.products p ON p.id=i.product_id
 LEFT JOIN public.sala_item_assignments a ON a.order_item_id=i.id AND a.session_id=so.session_id
 WHERE so.session_id=p_session AND o.status<>'cancelled';
 RETURN jsonb_build_object('bill',b,'lines',lines,'lines_match',line_cents=(b->>'consumption_cents')::bigint,'code_notice','Current catalog codes; not historical code snapshots');
END $fn$;
-- HW53 STATEMENT --
CREATE FUNCTION public.hw53_cash_detail(p_session uuid) RETURNS jsonb LANGUAGE sql STABLE SET search_path TO '' AS $fn$ select private.hw53_cash_detail(p_session) $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_cash_detail(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION public.hw53_cash_detail(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION private.hw53_cash_detail(uuid) TO authenticated;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION public.hw53_cash_detail(uuid) TO authenticated;



-- SECTION 5: docs/v5-3/qr-admin-candidate.sql (blob c54d4b05e4472a36607bc75f95f50fbd7a229d7b)
CREATE FUNCTION private.hw53_list_qrs() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE r jsonb;
BEGIN
 if auth.uid() is null or not public.is_homelywood_admin() then raise exception 'Admin required' using errcode='42501';end if;
 select coalesce(jsonb_agg(jsonb_build_object('table_number',q.table_number,'qr_key',q.qr_key,'created_at',q.created_at) order by q.table_number::integer),'[]'::jsonb) into r from private.hw53_qr_registry q;
 return r;
END $fn$;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_staff_resolve_qr(p_qr uuid) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE n text;
BEGIN
 if auth.uid() is null or not public.staff_has_operation_access('waiter','view_tables') then raise exception 'Sala operation denied' using errcode='42501';end if;
 select table_number into n from private.hw53_qr_registry where qr_key=p_qr;
 if not found then raise exception 'Table unavailable' using errcode='22023';end if;
 return n;
END $fn$;
-- HW53 STATEMENT --
CREATE FUNCTION public.hw53_list_qrs() RETURNS jsonb LANGUAGE sql STABLE SET search_path TO '' AS $fn$ select private.hw53_list_qrs() $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_list_qrs() FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION private.hw53_list_qrs() TO authenticated;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION public.hw53_list_qrs() FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION public.hw53_list_qrs() TO authenticated;
-- HW53 STATEMENT --
CREATE FUNCTION public.hw53_staff_resolve_qr(p_qr uuid) RETURNS text LANGUAGE sql STABLE SET search_path TO '' AS $fn$ select private.hw53_staff_resolve_qr(p_qr) $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_staff_resolve_qr(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION private.hw53_staff_resolve_qr(uuid) TO authenticated;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION public.hw53_staff_resolve_qr(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION public.hw53_staff_resolve_qr(uuid) TO authenticated;



-- SECTION 6: docs/v5-3/catalog-parity-candidate.sql (blob b6a9c7e0ed659ce619ba264209bdb4052ffc8777)
CREATE FUNCTION private.hw53_allowed_options(p_code integer,p_group integer)
RETURNS TABLE(bacco_code integer,label text,price numeric)
LANGUAGE sql STABLE SET search_path TO '' AS $fn$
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
$fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_allowed_options(integer,integer) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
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
$function$;
-- HW53 STATEMENT --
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
$function$;
-- HW53 STATEMENT --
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
  v_payload jsonb:='[]'::jsonb;
  v_quote jsonb;
  v_original jsonb;
  v_index integer:=0;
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

  perform private.hw53_assert_unfrozen(s.id);
  if exists(select 1 from public.sala_payments where session_id=s.id) then raise exception 'Payment already registered' using errcode='22023';end if;
  for v_item in select value from jsonb_array_elements(p_items) loop
    v_person:=coalesce((v_item->>'person_id')::integer,0);
    if v_person<0 or v_person>s.covers then raise exception 'Invalid person' using errcode='22023';end if;
    select p.bacco_code into v_code from public.products p where p.id=(v_item->>'product_id')::uuid;
    if not found or v_code is null then raise exception 'Product unavailable or not found' using errcode='22023';end if;
    if v_item->>'unit_price' is null or v_item->>'line_total' is null then raise exception 'Expected prices required' using errcode='22023';end if;
    v_total:=v_total+(v_item->>'line_total')::numeric;
    v_payload:=v_payload||jsonb_build_array(jsonb_build_object('bacco_product_code',v_code,'quantity',v_item->'quantity','unit_price',v_item->'unit_price','line_total',v_item->'line_total','selected_options',coalesce(v_item->'selected_options','[]'::jsonb)));
  end loop;
  v_quote:=private.hw53_quote_dine_in(jsonb_build_object('order_type','dine_in','total',v_total),v_payload);
  v_total:=(v_quote->>'total')::numeric;
  insert into public.orders(order_type,table_number,notes,status,payment_status,subtotal,cover_charge,total,assigned_waiter)
  values('dine_in',trim(p_table_number),nullif(trim(p_notes),''),'received','unpaid',v_total,0,v_total,v_user)
  returning id into v_order_id;
  insert into public.sala_session_orders(order_id,session_id) values(v_order_id,s.id);
  for v_item in select value from jsonb_array_elements(v_quote->'items') loop
    v_original:=p_items->v_index;
    if (v_item->>'product_id')::uuid is distinct from (v_original->>'product_id')::uuid then raise exception 'Product mapping changed' using errcode='40001';end if;
    insert into public.order_items(order_id,product_id,product_name,quantity,unit_price,selected_options,notes,line_total)
    values(v_order_id,(v_item->>'product_id')::uuid,v_item->>'catalog_name',(v_item->>'quantity')::integer,(v_item->>'base_price')::numeric,v_item->'selected_options',nullif(trim(v_original->>'notes'),''),(v_item->>'line_total')::numeric) returning id into v_item_id;
    insert into public.sala_item_assignments(order_item_id,session_id,person_number,assigned_by) values(v_item_id,s.id,coalesce((v_original->>'person_id')::integer,0),v_user);
    v_index:=v_index+1;
  end loop;
  insert into public.order_events(order_id,actor_id,event_type,details)
  values(v_order_id,v_user,'sent_to_kitchen',
         jsonb_build_object('table_number',trim(p_table_number),'total',v_total,'items_count',jsonb_array_length(p_items)));
  return v_order_id;
end;
$function$;



-- SECTION 7: docs/v5-3/department-routing-foundation-candidate.sql (blob 034795f3d1686a85af9e4bb15ccc9489b5f3fdcb)
-- DESIGN CANDIDATE ONLY. Not standalone deployable: requires department status RPC,
-- permissions, updated Kitchen/Bar UI, complete regression, and approved beverage catalog.
-- Apply in one transaction at controlled cutover; no active dine-in orders may remain.
-- Historical closed orders intentionally not backfilled.
DO $guard$
BEGIN
 IF EXISTS(SELECT 1 FROM public.orders WHERE order_type='dine_in' AND status IN ('received','accepted','preparing','ready')) THEN
  RAISE EXCEPTION 'Department routing requires drained dine-in queue';
 END IF;
END $guard$;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_department_for_group(p_code integer) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path TO '' AS $fn$
 SELECT CASE
 WHEN p_code IN (1400,1500,1600,1700,1800,1900,1950,2000,2050,2100,2900) THEN 'bar'
 WHEN p_code IN (2200,9030,9031,9032,9033,9034,9035,2300,2500,2800,9036,3100) THEN 'kitchen'
 ELSE NULL END
$fn$;
-- HW53 STATEMENT --
CREATE TABLE private.hw53_item_departments (
 order_item_id uuid PRIMARY KEY REFERENCES public.order_items(id),
 order_id uuid NOT NULL REFERENCES public.orders(id),
 category_code integer NOT NULL,
 department text NOT NULL CHECK(department IN ('bar','kitchen')),
 created_at timestamptz NOT NULL DEFAULT now()
);
-- HW53 STATEMENT --
CREATE INDEX hw53_item_departments_order ON private.hw53_item_departments(order_id,department);
-- HW53 STATEMENT --
CREATE TABLE private.hw53_department_progress (
 order_id uuid NOT NULL REFERENCES public.orders(id),
 department text NOT NULL CHECK(department IN ('bar','kitchen')),
 status text NOT NULL DEFAULT 'received' CHECK(status IN ('received','accepted','preparing','ready')),
 revision bigint NOT NULL DEFAULT 0,
 actor_id uuid REFERENCES public.profiles(id),
 updated_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(order_id,department)
);
-- HW53 STATEMENT --
ALTER TABLE private.hw53_item_departments ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.hw53_department_progress ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.hw53_item_departments,private.hw53_department_progress FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION private.hw53_department_for_group(integer) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_snapshot_department() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE o public.orders; category_code integer; dest text;
BEGIN
 SELECT * INTO o FROM public.orders WHERE id=NEW.order_id;
 IF o.order_type IS DISTINCT FROM 'dine_in' THEN RETURN NEW; END IF;
 IF o.status IS DISTINCT FROM 'received' OR NOT EXISTS(
  SELECT 1 FROM public.sala_session_orders so JOIN public.sala_table_sessions s ON s.id=so.session_id
  WHERE so.order_id=NEW.order_id AND s.closed_at IS NULL
 ) THEN RAISE EXCEPTION 'Routing requires new order in open table session' USING errcode='22023'; END IF;
 SELECT c.bacco_code INTO category_code FROM public.products p JOIN public.categories c ON c.id=p.category_id WHERE p.id=NEW.product_id;
 dest:=private.hw53_department_for_group(category_code);
 IF dest IS NULL THEN RAISE EXCEPTION 'Product department missing: review catalog' USING errcode='22023'; END IF;
 INSERT INTO private.hw53_item_departments(order_item_id,order_id,category_code,department)
 VALUES(NEW.id,NEW.order_id,category_code,dest);
 INSERT INTO private.hw53_department_progress(order_id,department) VALUES(NEW.order_id,dest)
 ON CONFLICT(order_id,department) DO NOTHING;
 RETURN NEW;
END $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_snapshot_department() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER hw53_snapshot_department AFTER INSERT ON public.order_items
FOR EACH ROW EXECUTE FUNCTION private.hw53_snapshot_department();
-- HW53 STATEMENT --
-- Compute overall preparation state from the least advanced relevant department.
-- Completed/cancelled remain order-level terminal states, governed by existing accounting guards.
CREATE FUNCTION private.hw53_aggregate_department_state(p_states text[]) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path TO '' AS $fn$
 SELECT CASE
 WHEN coalesce(cardinality(p_states),0)=0 OR EXISTS(SELECT 1 FROM unnest(p_states) s WHERE s IS NULL OR s NOT IN ('received','accepted','preparing','ready')) THEN NULL
 WHEN 'received'=ANY(p_states) THEN 'received'
 WHEN 'accepted'=ANY(p_states) THEN 'accepted'
 WHEN 'preparing'=ANY(p_states) THEN 'preparing'
 ELSE 'ready' END
$fn$;
REVOKE ALL ON FUNCTION private.hw53_aggregate_department_state(text[]) FROM PUBLIC,anon,authenticated,service_role;
-- IMPORTANT: existing staff_update_table_order_status still updates the entire order.
-- Do not apply this foundation until it is replaced by a department-aware guarded path.



-- SECTION 8: docs/v5-3/department-operations-candidate.sql (blob 762836b867f67a8278307cf7eb50aae3948793b0)
-- Candidate only, after routing foundation and before matching UI activation.
-- Do not apply to shared V5.2 database. Bar permission provisioning and Admin onboarding require review.
ALTER TABLE public.staff_area_permissions DROP CONSTRAINT staff_area_permissions_area_key_check,
 ADD CONSTRAINT staff_area_permissions_area_key_check CHECK(area_key IN ('management','kitchen','cash','waiter','delivery','community','bar'));
ALTER TABLE public.staff_operation_permissions DROP CONSTRAINT staff_operation_permissions_area_key_check,
 ADD CONSTRAINT staff_operation_permissions_area_key_check CHECK(area_key IN ('management','kitchen','cash','waiter','delivery','community','bar'));

CREATE FUNCTION private.hw53_department_allowed(p_department text,p_operation text) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $fn$
 SELECT coalesce(auth.uid() IS NOT NULL AND p_department IN ('kitchen','bar')
 AND p_operation IN ('view_orders','update_order_status')
 AND public.staff_has_operation_access(p_department,p_operation)
 AND (p_department='kitchen' OR public.is_homelywood_admin() OR EXISTS(
   SELECT 1 FROM public.staff_operation_permissions x WHERE x.user_id=auth.uid()
    AND x.area_key='bar' AND x.operation_key=p_operation AND x.can_execute
 )),false)
$fn$;
REVOKE ALL ON FUNCTION private.hw53_department_allowed(text,text) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION private.hw53_department_queue(p_department text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE result jsonb;
BEGIN
 IF NOT private.hw53_department_allowed(p_department,'view_orders') THEN RAISE EXCEPTION 'Department not authorized' USING errcode='42501'; END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object(
 'id',o.id,'order_number',o.order_number,'table_number',o.table_number,'order_type',o.order_type,
 'status',d.status,'revision',d.revision,'created_at',o.created_at,'notes',o.notes,
 'items',(SELECT jsonb_agg(jsonb_build_object('product_name',i.product_name,'quantity',i.quantity,'selected_options',i.selected_options,'notes',i.notes) ORDER BY i.created_at,i.id)
 FROM private.hw53_item_departments x JOIN public.order_items i ON i.id=x.order_item_id
 WHERE x.order_id=o.id AND x.department=p_department)
 ) ORDER BY o.created_at DESC,o.id),'[]'::jsonb) INTO result
 FROM private.hw53_department_progress d JOIN public.orders o ON o.id=d.order_id
 JOIN public.sala_session_orders so ON so.order_id=o.id JOIN public.sala_table_sessions s ON s.id=so.session_id
 WHERE d.department=p_department AND o.order_type='dine_in' AND o.status IN ('received','accepted','preparing','ready') AND s.closed_at IS NULL;
 RETURN result;
END $fn$;

CREATE FUNCTION private.hw53_department_advance(p_order uuid,p_department text,p_revision bigint,p_status text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE sid uuid; s public.sala_table_sessions; o public.orders; d private.hw53_department_progress; combined text;
BEGIN
 IF NOT private.hw53_department_allowed(p_department,'view_orders') OR NOT private.hw53_department_allowed(p_department,'update_order_status') THEN RAISE EXCEPTION 'Department operation not authorized' USING errcode='42501'; END IF;
 IF p_revision IS NULL OR p_status IS NULL OR p_status NOT IN ('accepted','preparing','ready') THEN RAISE EXCEPTION 'Invalid transition' USING errcode='22023'; END IF;
 SELECT session_id INTO sid FROM public.sala_session_orders WHERE order_id=p_order;
 SELECT * INTO s FROM public.sala_table_sessions WHERE id=sid FOR UPDATE;
 IF NOT FOUND OR s.closed_at IS NOT NULL THEN RAISE EXCEPTION 'Session unavailable' USING errcode='22023'; END IF;
 SELECT * INTO o FROM public.orders WHERE id=p_order AND order_type='dine_in' FOR UPDATE;
 IF NOT FOUND OR o.status NOT IN ('received','accepted','preparing','ready') THEN RAISE EXCEPTION 'Order unavailable' USING errcode='22023'; END IF;
 SELECT * INTO d FROM private.hw53_department_progress WHERE order_id=p_order AND department=p_department FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Department unavailable' USING errcode='22023'; END IF;
 IF d.status=p_status AND d.revision=p_revision+1 THEN RETURN jsonb_build_object('status',d.status,'revision',d.revision,'order_status',o.status); END IF;
 IF d.revision IS DISTINCT FROM p_revision THEN RAISE EXCEPTION 'Department changed; refresh' USING errcode='40001'; END IF;
 IF NOT ((d.status='received' AND p_status='accepted') OR (d.status='accepted' AND p_status='preparing') OR (d.status='preparing' AND p_status='ready')) THEN RAISE EXCEPTION 'Invalid department transition' USING errcode='22023'; END IF;
 UPDATE private.hw53_department_progress SET status=p_status,revision=revision+1,actor_id=auth.uid(),updated_at=now()
 WHERE order_id=p_order AND department=p_department RETURNING * INTO d;
 SELECT private.hw53_aggregate_department_state(array_agg(status)) INTO combined FROM private.hw53_department_progress WHERE order_id=p_order;
 IF combined IS NULL THEN RAISE EXCEPTION 'Department state invalid' USING errcode='22023'; END IF;
 UPDATE public.orders SET status=combined,updated_at=now() WHERE id=p_order;
 INSERT INTO public.order_events(order_id,actor_id,event_type,details)
 VALUES(p_order,auth.uid(),'status_changed',jsonb_build_object('department',p_department,'department_status',p_status,'from',o.status,'to',combined,'department_revision',d.revision));
 RETURN jsonb_build_object('status',d.status,'revision',d.revision,'order_status',combined);
END $fn$;

CREATE FUNCTION private.hw53_sala_department_status(p_session uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE result jsonb;
BEGIN
 IF auth.uid() IS NULL OR NOT (public.staff_has_operation_access('waiter','view_tables') OR public.staff_has_operation_access('cash','view_orders')) THEN RAISE EXCEPTION 'Not authorized' USING errcode='42501'; END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('order_id',d.order_id,'department',d.department,'status',d.status,'revision',d.revision)),'[]'::jsonb) INTO result
 FROM private.hw53_department_progress d JOIN public.sala_session_orders so ON so.order_id=d.order_id
 JOIN public.sala_table_sessions s ON s.id=so.session_id JOIN public.orders o ON o.id=d.order_id
 WHERE so.session_id=p_session AND s.closed_at IS NULL AND o.status IN ('received','accepted','preparing','ready');
 RETURN result;
END $fn$;

CREATE FUNCTION public.hw53_department_queue(p_department text) RETURNS jsonb LANGUAGE sql STABLE SET search_path TO '' AS $fn$ SELECT private.hw53_department_queue(p_department) $fn$;
CREATE FUNCTION public.hw53_department_advance(p_order uuid,p_department text,p_revision bigint,p_status text) RETURNS jsonb LANGUAGE sql SET search_path TO '' AS $fn$ SELECT private.hw53_department_advance(p_order,p_department,p_revision,p_status) $fn$;
CREATE FUNCTION public.hw53_sala_department_status(p_session uuid) RETURNS jsonb LANGUAGE sql STABLE SET search_path TO '' AS $fn$ SELECT private.hw53_sala_department_status(p_session) $fn$;
REVOKE ALL ON FUNCTION private.hw53_department_queue(text),public.hw53_department_queue(text),private.hw53_department_advance(uuid,text,bigint,text),public.hw53_department_advance(uuid,text,bigint,text),private.hw53_sala_department_status(uuid),public.hw53_sala_department_status(uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION private.hw53_department_queue(text),public.hw53_department_queue(text),private.hw53_department_advance(uuid,text,bigint,text),public.hw53_department_advance(uuid,text,bigint,text),private.hw53_sala_department_status(uuid),public.hw53_sala_department_status(uuid) TO authenticated;

-- Prevent old UI/RPC from prematurely advancing an entire mixed order.
CREATE OR REPLACE FUNCTION public.staff_update_table_order_status(p_order_id uuid, p_status text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_user uuid := (select auth.uid()); v_current text; v_session uuid; v_closed_at timestamptz;
begin
 if v_user is null or not public.staff_has_operation_access('kitchen','update_order_status') then raise exception 'Kitchen operation not authorized' using errcode='42501'; end if;
 if p_status not in ('accepted','preparing','ready','completed','cancelled') then raise exception 'Invalid status' using errcode='22023'; end if;
 -- Serialize cancellation and status changes with checkout and closure.
 select so.session_id into v_session from public.sala_session_orders so where so.order_id=p_order_id;
 if v_session is not null then
   select closed_at into v_closed_at from public.sala_table_sessions where id=v_session for update;
   if v_closed_at is not null then raise exception 'Session closed' using errcode='22023';end if;
   if p_status='cancelled' then perform private.hw53_assert_unfrozen(v_session);end if;
   if p_status='cancelled' and exists(select 1 from public.sala_payments where session_id=v_session) then
     raise exception 'Payment recorded: accounting adjustment required' using errcode='22023';
   end if;
 end if;
 select status into v_current from public.orders where id=p_order_id and order_type='dine_in' for update;
 if not found then raise exception 'Table order not found' using errcode='P0002'; end if;
 if p_status IN ('accepted','preparing','ready') THEN
   raise exception 'Use department preparation endpoint' using errcode='22023';
 end if;
 if p_status='completed' AND (
   NOT EXISTS(SELECT 1 FROM private.hw53_department_progress d WHERE d.order_id=p_order_id)
   OR EXISTS(SELECT 1 FROM private.hw53_department_progress d WHERE d.order_id=p_order_id AND d.status<>'ready')
 ) THEN raise exception 'Departments not ready' using errcode='22023'; END IF;
 if not ((v_current='received' and p_status in ('accepted','preparing','cancelled')) or (v_current='accepted' and p_status in ('preparing','cancelled')) or (v_current='preparing' and p_status in ('ready','cancelled')) or (v_current='ready' and p_status='completed')) then raise exception 'Invalid status transition: % -> %',v_current,p_status using errcode='22023'; end if;
 update public.orders set status=p_status,updated_at=now() where id=p_order_id;
 insert into public.order_events(order_id,actor_id,event_type,details) values(p_order_id,v_user,'status_changed',jsonb_build_object('from',v_current,'to',p_status));
end; $function$;



-- SECTION 9: docs/v5-3/counter-account-candidate.sql (blob 011d6578c61dc16f80b9655255fec2dc08053d23)
-- DESIGN CANDIDATE. Not independently deployable.
-- Apply only after catalog-parity, department-routing/operations, and waiter/Bar permissions,
-- together with updated Sala/Cash/Kitchen/Admin views and after isolated integration tests.
-- Internal order_type remains dine_in for compatibility with the approved routing/ledger.
-- session_kind is authoritative: counter accounts are never physical tables or QR targets.
ALTER TABLE public.sala_table_sessions ADD COLUMN session_kind text NOT NULL DEFAULT 'table';
ALTER TABLE public.sala_table_sessions DROP CONSTRAINT sala_table_sessions_covers_check,
 DROP CONSTRAINT sala_table_sessions_table_number_check,
 ADD CONSTRAINT hw53_session_kind_check CHECK(
 (session_kind='table' AND covers BETWEEN 1 AND 60 AND table_number ~ '^[1-9][0-9]{0,3}$') OR
 (session_kind='counter' AND covers=0 AND table_number='B-'||id::text)
 );

-- Existing V5.3 QR issuance is automatic on every session INSERT. Limit it to
-- physical tables BEFORE installing the counter QR denial trigger.
CREATE OR REPLACE FUNCTION private.hw53_open_access_trigger() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
BEGIN
 IF NEW.session_kind='table' AND NEW.closed_at IS NULL THEN
  INSERT INTO private.hw53_table_access(session_id,issued_by) VALUES(NEW.id,NEW.responsible_id) ON CONFLICT(session_id) DO NOTHING;
 END IF;
 RETURN NEW;
END $fn$;
REVOKE ALL ON FUNCTION private.hw53_open_access_trigger() FROM PUBLIC,anon,authenticated,service_role;

CREATE TABLE private.hw53_counter_requests (
 request_id uuid PRIMARY KEY,
 session_id uuid NOT NULL UNIQUE REFERENCES public.sala_table_sessions(id),
 order_id uuid NOT NULL UNIQUE REFERENCES public.orders(id),
 actor_id uuid NOT NULL REFERENCES public.profiles(id),
 raw_items jsonb NOT NULL,
 expected_total numeric NOT NULL,
 notes text,
 created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE private.hw53_counter_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.hw53_counter_requests FROM PUBLIC,anon,authenticated,service_role;

-- Preserve account type and identity after creation.
CREATE FUNCTION private.hw53_guard_session_identity() RETURNS trigger
LANGUAGE plpgsql SET search_path TO '' AS $fn$
BEGIN
 IF NEW.session_kind IS DISTINCT FROM OLD.session_kind OR
 (OLD.session_kind='counter' AND (NEW.id IS DISTINCT FROM OLD.id OR NEW.table_number IS DISTINCT FROM OLD.table_number)) THEN
  RAISE EXCEPTION 'Session identity immutable' USING errcode='22023';
 END IF;
 RETURN NEW;
END $fn$;
REVOKE ALL ON FUNCTION private.hw53_guard_session_identity() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER hw53_guard_session_identity BEFORE UPDATE ON public.sala_table_sessions
FOR EACH ROW EXECUTE FUNCTION private.hw53_guard_session_identity();

-- A quick sale has exactly one order. No later Sala order can join it.
CREATE FUNCTION private.hw53_guard_counter_link() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE s public.sala_table_sessions; o public.orders;
BEGIN
 SELECT * INTO s FROM public.sala_table_sessions WHERE id=NEW.session_id FOR UPDATE;
 IF s.session_kind='counter' THEN
  IF s.closed_at IS NOT NULL OR EXISTS(SELECT 1 FROM public.sala_session_orders WHERE session_id=s.id) THEN
   RAISE EXCEPTION 'Counter account already has its order' USING errcode='22023';
  END IF;
  SELECT * INTO o FROM public.orders WHERE id=NEW.order_id;
  IF o.table_number IS DISTINCT FROM s.table_number OR o.order_type IS DISTINCT FROM 'dine_in' OR o.cover_charge IS DISTINCT FROM 0::numeric THEN
   RAISE EXCEPTION 'Invalid counter order' USING errcode='22023';
  END IF;
 END IF;
 RETURN NEW;
END $fn$;
REVOKE ALL ON FUNCTION private.hw53_guard_counter_link() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER hw53_guard_counter_link BEFORE INSERT ON public.sala_session_orders
FOR EACH ROW EXECUTE FUNCTION private.hw53_guard_counter_link();

-- A counter account cannot issue a customer QR access token or accept QR requests.
CREATE FUNCTION private.hw53_guard_counter_customer_access() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
BEGIN
 IF EXISTS(SELECT 1 FROM public.sala_table_sessions WHERE id=NEW.session_id AND session_kind='counter') THEN
  RAISE EXCEPTION 'Counter account has no QR access' USING errcode='22023';
 END IF;
 RETURN NEW;
END $fn$;
REVOKE ALL ON FUNCTION private.hw53_guard_counter_customer_access() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER hw53_counter_no_qr BEFORE INSERT OR UPDATE ON private.hw53_table_access
FOR EACH ROW EXECUTE FUNCTION private.hw53_guard_counter_customer_access();
CREATE TRIGGER hw53_counter_no_customer_request BEFORE INSERT OR UPDATE ON private.hw53_dine_requests
FOR EACH ROW EXECUTE FUNCTION private.hw53_guard_counter_customer_access();

-- A distinct operation grant is required, not the area's default permission fallback.
CREATE FUNCTION private.hw53_counter_create(p_request uuid,p_items jsonb,p_expected_total numeric,p_notes text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE sid uuid; oid uuid; iid uuid; actor uuid:=auth.uid(); existing private.hw53_counter_requests;
 q jsonb; item jsonb; total numeric; notes_clean text:=nullif(btrim(p_notes),'');
BEGIN
 IF actor IS NULL OR NOT public.staff_has_operation_access('cash','view_orders')
 OR NOT public.staff_has_operation_access('cash','register_payment')
 OR NOT public.staff_has_area_access('bar')
 OR NOT (public.is_homelywood_admin() OR EXISTS(
  SELECT 1 FROM public.staff_operation_permissions WHERE user_id=actor AND area_key='bar' AND operation_key='create_counter_sale' AND can_execute
 )) THEN RAISE EXCEPTION 'Counter sale not authorized' USING errcode='42501'; END IF;
 IF p_request IS NULL OR p_expected_total IS NULL OR p_expected_total<=0 OR length(notes_clean)>500 THEN
  RAISE EXCEPTION 'Invalid counter request' USING errcode='22023';
 END IF;
 -- Serialize identical creation attempts. No duplicate account or preparation order on retry.
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('hw53-counter:'||p_request::text,0));
 SELECT * INTO existing FROM private.hw53_counter_requests WHERE request_id=p_request;
 IF FOUND THEN
  IF existing.actor_id IS DISTINCT FROM actor OR existing.raw_items IS DISTINCT FROM p_items OR
   existing.expected_total IS DISTINCT FROM p_expected_total OR existing.notes IS DISTINCT FROM notes_clean THEN
   RAISE EXCEPTION 'Request identifier already used' USING errcode='22023';
  END IF;
  RETURN jsonb_build_object('session_id',existing.session_id,'order_id',existing.order_id,'total_cents',round(existing.expected_total*100)::bigint);
 END IF;
 -- Use the same price/variant/availability validation as approved dine-in.
 q:=private.hw53_quote_dine_in(jsonb_build_object('order_type','dine_in','total',p_expected_total),p_items);
 total:=(q->>'total')::numeric;
 IF total<=0 THEN RAISE EXCEPTION 'Invalid total' USING errcode='22023'; END IF;
 sid:=gen_random_uuid();
 INSERT INTO public.sala_table_sessions(id,table_number,covers,responsible_id,session_kind)
 VALUES(sid,'B-'||sid::text,0,actor,'counter');
 INSERT INTO public.orders(order_type,table_number,notes,status,payment_status,subtotal,cover_charge,total,assigned_waiter)
 VALUES('dine_in','B-'||sid::text,notes_clean,'received','unpaid',total,0,total,actor) RETURNING id INTO oid;
 INSERT INTO public.sala_session_orders(order_id,session_id) VALUES(oid,sid);
 FOR item IN SELECT value FROM jsonb_array_elements(q->'items') LOOP
  INSERT INTO public.order_items(order_id,product_id,product_name,quantity,unit_price,selected_options,line_total)
  VALUES(oid,(item->>'product_id')::uuid,item->>'catalog_name',(item->>'quantity')::integer,(item->>'base_price')::numeric,item->'selected_options',(item->>'line_total')::numeric) RETURNING id INTO iid;
  INSERT INTO public.sala_item_assignments(order_item_id,session_id,person_number,assigned_by) VALUES(iid,sid,0,actor);
 END LOOP;
 INSERT INTO private.hw53_counter_requests(request_id,session_id,order_id,actor_id,raw_items,expected_total,notes)
 VALUES(p_request,sid,oid,actor,p_items,p_expected_total,notes_clean);
 INSERT INTO public.order_events(order_id,actor_id,event_type,details)
 VALUES(oid,actor,'sent_to_kitchen',jsonb_build_object('source','counter','session_id',sid,'total',total));
 RETURN jsonb_build_object('session_id',sid,'order_id',oid,'total_cents',round(total*100)::bigint);
END $fn$;
CREATE FUNCTION public.hw53_counter_create(p_request uuid,p_items jsonb,p_expected_total numeric,p_notes text DEFAULT NULL) RETURNS jsonb
LANGUAGE sql SET search_path TO '' AS $fn$ SELECT private.hw53_counter_create(p_request,p_items,p_expected_total,p_notes) $fn$;
REVOKE ALL ON FUNCTION private.hw53_counter_create(uuid,jsonb,numeric,text),public.hw53_counter_create(uuid,jsonb,numeric,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION private.hw53_counter_create(uuid,jsonb,numeric,text),public.hw53_counter_create(uuid,jsonb,numeric,text) TO authenticated;

-- RELEASE GATES:
-- 1. Audit all session and order constraints, triggers, other RPCs, RLS and direct privileges.
-- 2. Grant create_counter_sale explicitly only after approval and tests.
-- 3. Filter physical Sala and QR views by session_kind='table'; separate counter accounts in Cash.
-- 4. Department queue exposes session_kind and short display identifier, not physical table label.
-- 5. Existing accounting RPCs reserve/confirm by session id with p_person=null; no cover/assignment edits.
-- 6. Cash/Manager summary distinguishes counter from physical tables; total ledger remains common.
-- 7. Existing closure must wait for all relevant preparation departments and zero residual.
-- 8. Persist create request on client before sending; retry same payload/request only.
-- 9. Validate cancellation, abandoned sale, uncertain payment, permission denial, concurrent sales,
--    zero cover, price/variant mismatch, QR exclusion, and unchanged table regression before activation.
-- No data migration or catalog activation in this candidate.



-- SECTION 10: docs/v5-3/waiter-multiarea-candidate.sql (blob 19d13c63e573619b06bd6baf1a1deca2b32ff52b)
-- Candidate only. Execute transactionally at coordinated V5.3 release, after snapshot of permission tables.
-- Exclude privileged profiles; leave inactive accounts unchanged. No Bar grant until area exists.
-- Explicitly deny unrelated operations in the known operational areas.
WITH target AS (
 SELECT id FROM public.profiles WHERE role='waiter' AND active AND NOT coalesce(is_admin,false) AND NOT coalesce(is_manager,false)
), area_policy(area_key,can_access) AS (
 VALUES ('waiter',true),('cash',true),('kitchen',true),('management',false),('delivery',false),('community',false)
)
INSERT INTO public.staff_area_permissions(user_id,area_key,can_access)
SELECT t.id,a.area_key,a.can_access FROM target t CROSS JOIN area_policy a
ON CONFLICT(user_id,area_key) DO UPDATE SET can_access=excluded.can_access,updated_at=now();

WITH target AS (
 SELECT id FROM public.profiles WHERE role='waiter' AND active AND NOT coalesce(is_admin,false) AND NOT coalesce(is_manager,false)
), op_policy(area_key,operation_key,can_execute) AS (
 VALUES
 ('waiter','view_tables',true),('waiter','create_order',true),('waiter','edit_order',true),
 ('waiter','cancel_order',false),('waiter','manage_reservations',false),
 ('cash','view_orders',true),('cash','register_payment',true),('cash','close_cash',true),('cash','issue_refund',false),
 ('kitchen','view_orders',true),('kitchen','acknowledge_orders',false),('kitchen','update_order_status',false),('kitchen','manage_stock',false),
 ('management','view_dashboard',false),('management','manage_staff',false),('management','manage_settings',false),('management','view_reports',false),
 ('delivery','view_deliveries',false),('delivery','assign_delivery',false),('delivery','update_delivery_status',false),
 ('community','view_customers',false),('community','manage_customer_profiles',false),('community','manage_promotions',false)
)
INSERT INTO public.staff_operation_permissions(user_id,area_key,operation_key,can_execute)
SELECT t.id,p.area_key,p.operation_key,p.can_execute FROM target t CROSS JOIN op_policy p
ON CONFLICT(user_id,area_key,operation_key) DO UPDATE SET can_execute=excluded.can_execute,updated_at=now();

-- Fail closed for any pre-existing operation keys outside the approved allowlist.
UPDATE public.staff_operation_permissions o SET can_execute=false,updated_at=now()
FROM public.profiles p
WHERE p.id=o.user_id AND p.role='waiter' AND p.active AND NOT coalesce(p.is_admin,false) AND NOT coalesce(p.is_manager,false)
AND o.can_execute AND NOT (
 (o.area_key='waiter' AND o.operation_key IN ('view_tables','create_order','edit_order')) OR
 (o.area_key='cash' AND o.operation_key IN ('view_orders','register_payment','close_cash')) OR
 (o.area_key='kitchen' AND o.operation_key='view_orders')
);



-- SECTION 11: docs/v5-3/bar-permissions-candidate.sql (blob 6a900e94c13d7bf4977f30b6ff5f308d99f759ca)
-- Candidate only, after department-operations-candidate.sql and waiter-multiarea-candidate.sql.
-- Existing Bar operation permission must be explicit, not area-default fallback.
WITH target AS (
 SELECT id FROM public.profiles WHERE role='waiter' AND active AND NOT coalesce(is_admin,false) AND NOT coalesce(is_manager,false)
)
INSERT INTO public.staff_area_permissions(user_id,area_key,can_access)
SELECT id,'bar',true FROM target
ON CONFLICT(user_id,area_key) DO UPDATE SET can_access=excluded.can_access,updated_at=now();
WITH target AS (
 SELECT id FROM public.profiles WHERE role='waiter' AND active AND NOT coalesce(is_admin,false) AND NOT coalesce(is_manager,false)
)
INSERT INTO public.staff_operation_permissions(user_id,area_key,operation_key,can_execute)
SELECT t.id,'bar',o.operation_key,true FROM target t CROSS JOIN (VALUES ('view_orders'),('update_order_status')) o(operation_key)
ON CONFLICT(user_id,area_key,operation_key) DO UPDATE SET can_execute=excluded.can_execute,updated_at=now();
-- Do not apply until backend/role provisioning/UI are tested together.
-- New waiter invitation endpoint and Admin preset still require adding Bar safely.
-- Bank quick-sale permissions are intentionally not granted by this script.



-- SECTION 12: docs/v5-3/counter-permission-candidate.sql (blob d3612ab75e22e7f97a16d9d718548ee320f31d8a)
-- Candidate only. Run after counter-account, Bar permissions and successful integrated tests.
-- Existing cash/payment permissions still mandatory; does not enable any catalog products.
WITH target AS (
 SELECT id FROM public.profiles WHERE role='waiter' AND active
 AND NOT coalesce(is_admin,false) AND NOT coalesce(is_manager,false)
)
INSERT INTO public.staff_operation_permissions(user_id,area_key,operation_key,can_execute)
SELECT id,'bar','create_counter_sale',true FROM target
ON CONFLICT(user_id,area_key,operation_key) DO UPDATE SET can_execute=excluded.can_execute,updated_at=now();
-- New staff onboarding must grant this same explicit permission when Bar is released.
-- Do not apply to production until all dependencies are tested.



-- SECTION 13: docs/v5-3/management-parity-candidate.sql (blob 11109251d0da9f434ddf382105dc73d13da47471)
-- V5.3 Management: use the same pending queue as Sala, only open sessions.
-- Apply after counter-account and catalog-parity, only in coordinated V5.3 rollout.
-- Existing authorization, ledger and reporting fields unchanged.
CREATE OR REPLACE FUNCTION private.manager_daily_operations(p_day date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE d date; lo timestamptz; hi timestamptz; output jsonb;
BEGIN
 if auth.uid() is null or not public.is_homelywood_manager() or not public.staff_has_operation_access('management','view_reports') then
   raise exception 'Management reports not authorized' using errcode='42501';
 end if;
 d:=coalesce(p_day,(now() at time zone 'Europe/Rome')::date);
 lo:=d::timestamp at time zone 'Europe/Rome';
 hi:=(d+1)::timestamp at time zone 'Europe/Rome';
 WITH receipts AS (
   select coalesce(sum(amount_cents),0)::bigint as paid_cents,
          coalesce(sum(amount_cents) filter(where method='cash'),0)::bigint as cash_cents,
          coalesce(sum(amount_cents) filter(where method='pos'),0)::bigint as pos_cents,
          count(*) as payment_count
   from public.sala_payments where created_at>=lo and created_at<hi
 ), closed AS (
   select s.id,s.closed_at,a.bill_snapshot,a.closed_at as audit_closed_at,
          coalesce((select sum(amount_cents) from public.sala_payments p where p.session_id=s.id),0)::bigint as ledger_cents
   from public.sala_table_sessions s left join public.sala_closure_audit a on a.session_id=s.id
   where s.closed_at>=lo and s.closed_at<hi
 ), checked AS (
   select *,coalesce(
       audit_closed_at=closed_at
       and bill_snapshot->>'session_id'=id::text
       and (bill_snapshot->>'total_cents')::bigint>=0
       and (bill_snapshot->>'total_cents')::bigint=(bill_snapshot->>'paid_cents')::bigint
       and (bill_snapshot->>'paid_cents')::bigint=ledger_cents
       and (bill_snapshot->>'remaining_cents')::bigint=0
       and (bill_snapshot->>'overpaid_cents')::bigint=0
       and (bill_snapshot->>'reconciliation_required')::boolean=false
       and (bill_snapshot->>'consumption_cents')::bigint+(bill_snapshot->>'cover_cents')::bigint=(bill_snapshot->>'total_cents')::bigint
       and not exists(select 1 from public.sala_session_orders so join public.orders o on o.id=so.order_id where so.session_id=closed.id and o.status not in ('completed','cancelled'))
       ,false) as verified
   from closed
 ), totals AS (
   select count(*) filter(where verified) as verified_closed_count,
          count(*) filter(where not verified) as unverified_closed_count,
          coalesce(sum((bill_snapshot->>'total_cents')::bigint) filter(where verified),0)::bigint as closed_total_cents,
          coalesce(sum((bill_snapshot->>'consumption_cents')::bigint) filter(where verified),0)::bigint as closed_consumption_cents,
          coalesce(sum((bill_snapshot->>'cover_cents')::bigint) filter(where verified),0)::bigint as closed_cover_cents
   from checked
 )
 select jsonb_build_object('day',d,'timezone','Europe/Rome','paid_cents',r.paid_cents,'cash_cents',r.cash_cents,'pos_cents',r.pos_cents,'payment_count',r.payment_count,
   'verified_closed_count',t.verified_closed_count,'unverified_closed_count',t.unverified_closed_count,
   'closed_total_cents',t.closed_total_cents,'closed_consumption_cents',t.closed_consumption_cents,'closed_cover_cents',t.closed_cover_cents,
   'open_sessions',(select count(*) from public.sala_table_sessions where closed_at is null and session_kind='table'),
   'open_counter_sessions',(select count(*) from public.sala_table_sessions where closed_at is null and session_kind='counter'),
   'open_accounting_alerts',(select count(*) from public.sala_accounting_alerts where status='open'),
   'pending_customer_requests',(select count(*) from private.hw53_dine_requests r join public.sala_table_sessions s on s.id=r.session_id where r.status='pending' and s.closed_at is null))
 into output from receipts r cross join totals t;
 return output;
END
$function$;



-- SECTION 14: docs/v5-3/roman-freeze-candidate.sql (blob 5acfd80781d7512131f761cdbda59ff618830638)
-- Candidate only. Apply after checkout-freeze and coordinated counter/department migrations.
-- Existing Roman tables and common ledger retained; no new payment system.
ALTER TABLE private.hw53_checkout_reservations ADD COLUMN roman_plan uuid REFERENCES public.sala_roman_plans(id), ADD COLUMN roman_person integer;
ALTER TABLE private.hw53_checkout_reservations ADD CONSTRAINT hw53_roman_reservation_pair CHECK ((roman_plan IS NULL AND roman_person IS NULL) OR (roman_plan IS NOT NULL AND roman_person BETWEEN 1 AND 60 AND roman_person IS NOT NULL AND person_number IS NULL));
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION private.hw53_reserve_payment(p_session uuid,p_request uuid,p_amount bigint,p_method text,p_expected_total bigint,p_expected_paid bigint,p_person integer) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE s public.sala_table_sessions; r private.hw53_checkout_reservations; b jsonb;
BEGIN
 if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') or not public.staff_has_operation_access('cash','register_payment') then raise exception 'Permission denied' using errcode='42501';end if;
 if p_request is null or p_amount is null or p_amount<=0 or p_method not in ('cash','pos') or p_method is null or p_expected_total is null or p_expected_paid is null then raise exception 'Invalid payment' using errcode='22023';end if;
 select * into s from public.sala_table_sessions where id=p_session for update;
 if not found then raise exception 'Session unavailable' using errcode='22023';end if;
 select * into r from private.hw53_checkout_reservations where request_id=p_request;
 if found then
  if r.session_id is distinct from p_session or r.actor_id is distinct from auth.uid() or r.amount_cents is distinct from p_amount or r.method is distinct from p_method or r.person_number is distinct from p_person or r.expected_total is distinct from p_expected_total or r.expected_paid is distinct from p_expected_paid or r.roman_plan is not null then raise exception 'Request identifier already used' using errcode='22023';end if;
  return jsonb_build_object('request_id',r.request_id,'state',r.state,'amount_cents',r.amount_cents);
 end if;
 if s.closed_at is not null then raise exception 'Session closed' using errcode='22023';end if;
 perform private.hw53_assert_unfrozen(p_session);
 if exists(select 1 from private.hw53_dine_requests where session_id=p_session and status='pending') then raise exception 'Pending customer requests: resolve in Sala' using errcode='22023';end if;
 if exists(select 1 from public.sala_roman_plans where session_id=p_session and cancelled_at is null) then raise exception 'Active Roman plan: manual review required' using errcode='22023';end if;
 b:=private.sala_payment_summary(p_session);
 if (b->>'reconciliation_required')::boolean or not coalesce((b->>'payment_enabled')::boolean,false) then raise exception 'Payment disabled' using errcode='22023';end if;
 if (b->>'total_cents')::bigint is distinct from p_expected_total or (b->>'paid_cents')::bigint is distinct from p_expected_paid then raise exception 'Bill changed' using errcode='40001';end if;
 if p_amount>(b->>'remaining_cents')::bigint then raise exception 'Amount exceeds balance' using errcode='22023';end if;
 if p_person is not null and (p_person<1 or p_person>s.covers or not exists(select 1 from jsonb_array_elements(b->'people') x where (x->>'person')::integer=p_person and (x->>'remaining_cents')::bigint>=p_amount)) then raise exception 'Amount exceeds person balance' using errcode='22023';end if;
 insert into private.hw53_checkout_reservations(request_id,session_id,actor_id,amount_cents,method,person_number,expected_total,expected_paid) values(p_request,p_session,auth.uid(),p_amount,p_method,p_person,p_expected_total,p_expected_paid) returning * into r;
 return jsonb_build_object('request_id',r.request_id,'state',r.state,'amount_cents',r.amount_cents);
END $fn$;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_reserve_roman(p_session uuid,p_request uuid,p_amount bigint,p_method text,p_expected_total bigint,p_expected_paid bigint,p_roman_plan uuid,p_roman_person integer) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE s public.sala_table_sessions; r private.hw53_checkout_reservations; b jsonb; p_person integer:=NULL; plan public.sala_roman_plans; share public.sala_roman_shares; expected bigint;
BEGIN
 if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') or not public.staff_has_operation_access('cash','register_payment') then raise exception 'Permission denied' using errcode='42501';end if;
 if p_request is null or p_amount is null or p_amount<=0 or p_method not in ('cash','pos') or p_method is null or p_expected_total is null or p_expected_paid is null then raise exception 'Invalid payment' using errcode='22023';end if;
 select * into s from public.sala_table_sessions where id=p_session for update;
 if not found then raise exception 'Session unavailable' using errcode='22023';end if;
 select * into r from private.hw53_checkout_reservations where request_id=p_request;
 if found then
  if r.session_id is distinct from p_session or r.actor_id is distinct from auth.uid() or r.amount_cents is distinct from p_amount or r.method is distinct from p_method or r.person_number is distinct from p_person or r.expected_total is distinct from p_expected_total or r.expected_paid is distinct from p_expected_paid or r.roman_plan is distinct from p_roman_plan or r.roman_person is distinct from p_roman_person then raise exception 'Request identifier already used' using errcode='22023';end if;
  return jsonb_build_object('request_id',r.request_id,'state',r.state,'amount_cents',r.amount_cents);
 end if;
 if s.closed_at is not null then raise exception 'Session closed' using errcode='22023';end if;
 perform private.hw53_assert_unfrozen(p_session);
 if exists(select 1 from private.hw53_dine_requests where session_id=p_session and status='pending') then raise exception 'Pending customer requests: resolve in Sala' using errcode='22023';end if;
 select * into plan from public.sala_roman_plans where id=p_roman_plan and session_id=p_session and cancelled_at is null;
 if not found then raise exception 'Roman plan unavailable' using errcode='22023';end if;
 select * into share from public.sala_roman_shares where plan_id=p_roman_plan and person_number=p_roman_person for update;
 if not found or share.payment_id is not null or share.amount_cents is distinct from p_amount then raise exception 'Roman share unavailable' using errcode='22023';end if;
 select plan.paid_before_cents+coalesce(sum(amount_cents) filter(where payment_id is not null),0) into expected from public.sala_roman_shares where plan_id=p_roman_plan;
 if expected is distinct from p_expected_paid or plan.total_cents+plan.paid_before_cents is distinct from p_expected_total then raise exception 'Roman plan changed' using errcode='40001';end if;
 b:=private.sala_payment_summary(p_session);
 if (b->>'reconciliation_required')::boolean or not coalesce((b->>'payment_enabled')::boolean,false) then raise exception 'Payment disabled' using errcode='22023';end if;
 if (b->>'total_cents')::bigint is distinct from p_expected_total or (b->>'paid_cents')::bigint is distinct from p_expected_paid then raise exception 'Bill changed' using errcode='40001';end if;
 if p_amount>(b->>'remaining_cents')::bigint then raise exception 'Amount exceeds balance' using errcode='22023';end if;
 if p_person is not null and (p_person<1 or p_person>s.covers or not exists(select 1 from jsonb_array_elements(b->'people') x where (x->>'person')::integer=p_person and (x->>'remaining_cents')::bigint>=p_amount)) then raise exception 'Amount exceeds person balance' using errcode='22023';end if;
 insert into private.hw53_checkout_reservations(request_id,session_id,actor_id,amount_cents,method,person_number,expected_total,expected_paid,roman_plan,roman_person) values(p_request,p_session,auth.uid(),p_amount,p_method,p_person,p_expected_total,p_expected_paid,p_roman_plan,p_roman_person) returning * into r;
 return jsonb_build_object('request_id',r.request_id,'state',r.state,'amount_cents',r.amount_cents);
END $fn$;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION private.sala_register_payment_core(p_session uuid, p_request uuid, p_amount bigint, p_method text, p_expected_total bigint, p_expected_paid bigint, p_person integer, p_roman_plan uuid)
 RETURNS sala_payments
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s public.sala_table_sessions; r public.sala_payments; b jsonb; reservation private.hw53_checkout_reservations;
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
if exists(select 1 from private.hw53_dine_requests where session_id=p_session and status='pending') then raise exception 'Pending customer requests: resolve in Sala' using errcode='22023';end if;
select * into reservation from private.hw53_checkout_reservations where request_id=p_request and state='reserved' for update;
if not found or reservation.session_id is distinct from p_session or reservation.actor_id is distinct from auth.uid() or reservation.amount_cents is distinct from p_amount or reservation.method is distinct from p_method or reservation.person_number is distinct from p_person or reservation.expected_total is distinct from p_expected_total or reservation.expected_paid is distinct from p_expected_paid or reservation.roman_plan is distinct from p_roman_plan then raise exception 'Matching checkout reservation required' using errcode='22023';end if;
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
update private.hw53_checkout_reservations set state='recorded',resolved_at=now(),resolved_by=auth.uid() where request_id=p_request;
return r;
end $function$;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION private.hw53_checkout_status(p_session uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE r private.hw53_checkout_reservations;
BEGIN
 if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') then raise exception 'Permission denied' using errcode='42501';end if;
 select * into r from private.hw53_checkout_reservations where session_id=p_session and state='reserved';
 if not found then return jsonb_build_object('reserved',false);end if;
 return jsonb_build_object('reserved',true,'mine',r.actor_id=auth.uid(),'request_id',case when r.actor_id=auth.uid() or public.is_homelywood_admin() then r.request_id else null end,'amount_cents',r.amount_cents,'method',r.method,'person_number',r.person_number,'expected_total',r.expected_total,'expected_paid',r.expected_paid,'roman_plan',r.roman_plan,'roman_person',r.roman_person,'created_at',r.created_at);
END $fn$;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION private.sala_create_roman_plan(p_session uuid, p_people integer[], p_expected_total bigint, p_expected_paid bigint)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s public.sala_table_sessions; b jsonb; people integer[]; n integer; amount bigint; pid uuid;
begin
 if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') or not public.staff_has_operation_access('cash','register_payment') then raise exception 'Permission denied' using errcode='42501';end if;
 select * into s from public.sala_table_sessions where id=p_session and closed_at is null for update;
 if s.id is null then raise exception 'Session unavailable';end if;
perform private.hw53_assert_unfrozen(s.id);
 if exists(select 1 from private.hw53_dine_requests where session_id=s.id and status='pending') then raise exception 'Pending customer requests: resolve in Sala' using errcode='22023';end if;
 if exists(select 1 from public.sala_roman_plans where session_id=s.id and cancelled_at is null) then raise exception 'Roman plan already exists' using errcode='22023';end if;
 b:=private.sala_payment_summary(p_session);
 if not coalesce((b->>'payment_enabled')::boolean,false) then raise exception 'Payment disabled';end if;
 if (b->>'total_cents')::bigint is distinct from p_expected_total or (b->>'paid_cents')::bigint is distinct from p_expected_paid then raise exception 'Bill changed' using errcode='40001';end if;
 select array_agg(distinct x order by x) into people from unnest(p_people) x;
 n:=coalesce(cardinality(people),0);amount:=(b->>'remaining_cents')::bigint;
 if n<2 or n>60 or amount<n or exists(select 1 from unnest(people) x where x is null or x<1 or x>s.covers) then raise exception 'Invalid participants';end if;
 insert into public.sala_roman_plans(session_id,total_cents,paid_before_cents,created_by) values(p_session,amount,p_expected_paid,auth.uid()) returning id into pid;
 insert into public.sala_roman_shares(plan_id,person_number,amount_cents) select pid,x,amount/n+case when ord<=mod(amount,n) then 1 else 0 end from unnest(people) with ordinality t(x,ord);
 return pid;
end $function$;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION private.sala_pay_roman_share(p_plan uuid, p_person integer, p_request uuid, p_method text)
 RETURNS sala_payments
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare plan public.sala_roman_plans; share public.sala_roman_shares; s public.sala_table_sessions; b jsonb; r public.sala_payments; expected bigint;
begin
 if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') or not public.staff_has_operation_access('cash','register_payment') then raise exception 'Permission denied' using errcode='42501';end if;
 select * into plan from public.sala_roman_plans where id=p_plan;
 select * into s from public.sala_table_sessions where id=plan.session_id for update;
 if s.id is null then raise exception 'Plan unavailable';end if;
 select * into plan from public.sala_roman_plans where id=p_plan;
 if plan.cancelled_at is not null then raise exception 'Plan cancelled';end if;
 select * into share from public.sala_roman_shares where plan_id=p_plan and person_number=p_person for update;
 if share.plan_id is null then raise exception 'Share unavailable';end if;
 if not exists(select 1 from private.hw53_checkout_reservations rr where rr.request_id=p_request and rr.session_id=s.id and rr.roman_plan=p_plan and rr.roman_person=p_person and rr.actor_id=auth.uid() and rr.method=p_method and rr.state in ('reserved','recorded')) then raise exception 'Matching Roman reservation required' using errcode='22023';end if;
 if share.payment_id is not null then
 select * into r from public.sala_payments where id=share.payment_id;
 if r.request_id=p_request and r.method=p_method and r.actor_id=auth.uid() then return r;end if;
 raise exception 'Share already paid';end if;
 b:=private.sala_payment_summary(s.id);
 select plan.paid_before_cents+coalesce(sum(amount_cents) filter(where payment_id is not null),0) into expected from public.sala_roman_shares where plan_id=p_plan;
 if (b->>'paid_cents')::bigint<>expected or (b->>'total_cents')::bigint<>plan.total_cents+plan.paid_before_cents then raise exception 'Roman plan no longer matches bill' using errcode='40001';end if;
 select * into r from private.sala_register_payment_core(s.id,p_request,share.amount_cents,p_method,(b->>'total_cents')::bigint,expected,null,p_plan);
 if exists(select 1 from public.sala_roman_shares where payment_id=r.id) then raise exception 'Payment already allocated';end if;
 update public.sala_roman_shares set payment_id=r.id where plan_id=p_plan and person_number=p_person;
 return r;
end $function$;
-- HW53 STATEMENT --
CREATE FUNCTION public.hw53_reserve_roman(p_session uuid,p_request uuid,p_amount bigint,p_method text,p_expected_total bigint,p_expected_paid bigint,p_roman_plan uuid,p_roman_person integer) RETURNS jsonb
LANGUAGE sql SET search_path TO '' AS $fn$ SELECT private.hw53_reserve_roman(p_session,p_request,p_amount,p_method,p_expected_total,p_expected_paid,p_roman_plan,p_roman_person) $fn$;
REVOKE ALL ON FUNCTION private.hw53_reserve_roman(uuid,uuid,bigint,text,bigint,bigint,uuid,integer),public.hw53_reserve_roman(uuid,uuid,bigint,text,bigint,bigint,uuid,integer) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION private.hw53_reserve_roman(uuid,uuid,bigint,text,bigint,bigint,uuid,integer),public.hw53_reserve_roman(uuid,uuid,bigint,text,bigint,bigint,uuid,integer) TO authenticated;
-- HW53 STATEMENT --
-- Freeze the plan's amount even between share payments. Session row is the common lock.
CREATE FUNCTION private.hw53_assert_no_roman_plan(p_session uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
BEGIN
 PERFORM 1 FROM public.sala_table_sessions WHERE id=p_session FOR UPDATE;
 IF EXISTS(SELECT 1 FROM public.sala_roman_plans WHERE session_id=p_session AND cancelled_at IS NULL) THEN
  RAISE EXCEPTION 'Roman plan active: cancel unpaid plan before changing bill' USING errcode='22023';
 END IF;
END $fn$;
REVOKE ALL ON FUNCTION private.hw53_assert_no_roman_plan(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_roman_guard_session() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
BEGIN
 IF NEW.covers IS DISTINCT FROM OLD.covers THEN PERFORM private.hw53_assert_no_roman_plan(OLD.id);END IF;
 RETURN NEW;
END $fn$;
CREATE TRIGGER hw53_roman_guard_session BEFORE UPDATE ON public.sala_table_sessions FOR EACH ROW EXECUTE FUNCTION private.hw53_roman_guard_session();
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_roman_guard_link() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
BEGIN
 IF TG_OP<>'INSERT' THEN PERFORM private.hw53_assert_no_roman_plan(OLD.session_id);END IF;
 IF TG_OP<>'DELETE' THEN PERFORM private.hw53_assert_no_roman_plan(NEW.session_id);END IF;
 IF TG_OP='DELETE' THEN RETURN OLD;ELSE RETURN NEW;END IF;
END $fn$;
CREATE TRIGGER hw53_roman_guard_link BEFORE INSERT OR UPDATE OR DELETE ON public.sala_session_orders FOR EACH ROW EXECUTE FUNCTION private.hw53_roman_guard_link();
CREATE TRIGGER hw53_roman_guard_cover BEFORE INSERT OR UPDATE OR DELETE ON public.sala_cover_selection FOR EACH ROW EXECUTE FUNCTION private.hw53_roman_guard_link();
CREATE TRIGGER hw53_roman_guard_assignment BEFORE INSERT OR UPDATE OR DELETE ON public.sala_item_assignments FOR EACH ROW EXECUTE FUNCTION private.hw53_roman_guard_link();
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_roman_guard_order() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE sid uuid;
BEGIN
 IF NEW.total IS DISTINCT FROM OLD.total OR NEW.cover_charge IS DISTINCT FROM OLD.cover_charge OR (NEW.status='cancelled' AND OLD.status IS DISTINCT FROM NEW.status) THEN
  SELECT session_id INTO sid FROM public.sala_session_orders WHERE order_id=OLD.id;
  IF sid IS NOT NULL THEN PERFORM private.hw53_assert_no_roman_plan(sid);END IF;
 END IF;
 RETURN NEW;
END $fn$;
CREATE TRIGGER hw53_roman_guard_order BEFORE UPDATE ON public.orders FOR EACH ROW EXECUTE FUNCTION private.hw53_roman_guard_order();
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_roman_guard_request() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
BEGIN
 IF NEW.status='pending' THEN PERFORM private.hw53_assert_no_roman_plan(NEW.session_id);END IF;
 RETURN NEW;
END $fn$;
CREATE TRIGGER hw53_roman_guard_request BEFORE INSERT ON private.hw53_dine_requests FOR EACH ROW EXECUTE FUNCTION private.hw53_roman_guard_request();
REVOKE ALL ON FUNCTION private.hw53_roman_guard_session(),private.hw53_roman_guard_link(),private.hw53_roman_guard_order(),private.hw53_roman_guard_request() FROM PUBLIC,anon,authenticated,service_role;
-- Release gates: real transactional tests; validate all direct mutation privileges and lock ordering.
-- No Roman plan for counter (zero covers means no eligible participants).
-- Existing generic ledger records Roman shares as general payments, with exact share link in sala_roman_shares.



-- SECTION 15: docs/v5-3/quick-beverage-candidate.sql (blob d9968d245ec8eea6517cc8528aae9f2f62b17ebb)
-- Candidate only. Apply after catalog-parity, department routing/operations, counter-account and Roman freeze.
-- Owner-approved generic staff beverage buttons: Shot 3.50, Drink 7.00, Birra 6.00.
-- No catalog product or fabricated Bacco code. Existing assigned waiter and immutable order line preserve actor/price.
-- Manual price allowed only for these three kinds, only in staff send/counter functions.
ALTER TABLE public.order_items ADD COLUMN quick_kind text;
ALTER TABLE public.order_items ADD CONSTRAINT hw53_quick_beverage_check CHECK (
 quick_kind IS NULL OR (
 quick_kind IN ('shot','drink','beer') AND product_id IS NULL
 AND product_name=CASE quick_kind WHEN 'shot' THEN 'Shot' WHEN 'drink' THEN 'Drink' WHEN 'beer' THEN 'Birra' END
 AND quantity BETWEEN 1 AND 99 AND unit_price BETWEEN 0.01 AND 999.99
 AND unit_price=round(unit_price,2) AND line_total=quantity*unit_price AND selected_options='[]'::jsonb
 )
);
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_quote_staff(p_items jsonb,p_expected_total numeric) RETURNS jsonb
LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE item jsonb; q jsonb; result jsonb:='[]'::jsonb; total numeric:=0; qty integer; unit numeric; line numeric; kind text; label text;
BEGIN
 IF auth.uid() IS NULL OR NOT (
 (public.staff_has_operation_access('waiter','view_tables') AND public.staff_has_operation_access('waiter','create_order'))
 OR (public.staff_has_operation_access('cash','view_orders') AND public.staff_has_operation_access('cash','register_payment'))
 ) THEN RAISE EXCEPTION 'Staff quote not authorized' USING errcode='42501';END IF;
 IF jsonb_typeof(p_items) IS DISTINCT FROM 'array' OR jsonb_array_length(p_items) NOT BETWEEN 1 AND 50 OR p_expected_total IS NULL THEN
  RAISE EXCEPTION 'Invalid staff order' USING errcode='22023';
 END IF;
 FOR item IN SELECT value FROM jsonb_array_elements(p_items) LOOP
  IF item ? 'quick_kind' THEN
   kind:=item->>'quick_kind';
   label:=CASE kind WHEN 'shot' THEN 'Shot' WHEN 'drink' THEN 'Drink' WHEN 'beer' THEN 'Birra' END;
   qty:=(item->>'quantity')::integer;unit:=(item->>'unit_price')::numeric;line:=(item->>'line_total')::numeric;
   IF label IS NULL OR item->>'product_id' IS NOT NULL OR item->>'bacco_product_code' IS NOT NULL
    OR qty IS NULL OR qty NOT BETWEEN 1 AND 99 OR unit IS NULL OR unit NOT BETWEEN 0.01 AND 999.99 OR unit<>round(unit,2)
    OR line IS DISTINCT FROM unit*qty OR coalesce(item->'selected_options','[]'::jsonb) IS DISTINCT FROM '[]'::jsonb
   THEN RAISE EXCEPTION 'Invalid quick beverage' USING errcode='22023';END IF;
   result:=result||jsonb_build_array(jsonb_build_object('quick_kind',kind,'product_id',NULL,'catalog_name',label,'quantity',qty,'base_price',unit,'unit_price',unit,'line_total',line,'selected_options','[]'::jsonb));
   total:=total+line;
  ELSE
   -- Keep existing catalog validation, including price/variant checks. Never allow arbitrary prices on food.
   q:=private.hw53_quote_dine_in(jsonb_build_object('order_type','dine_in','total',item->'line_total'),jsonb_build_array(item));
   result:=result||(q->'items');total:=total+(q->>'total')::numeric;
  END IF;
 END LOOP;
 IF total IS DISTINCT FROM p_expected_total THEN RAISE EXCEPTION 'Staff order total changed' USING errcode='22023';END IF;
 RETURN jsonb_build_object('total',total,'items',result);
END $fn$;
REVOKE ALL ON FUNCTION private.hw53_quote_staff(jsonb,numeric) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION private.hw53_snapshot_department() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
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
END $fn$;
-- HW53 STATEMENT --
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
  v_payload jsonb:='[]'::jsonb;
  v_quote jsonb;
  v_original jsonb;
  v_index integer:=0;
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

  perform private.hw53_assert_unfrozen(s.id);
  if exists(select 1 from public.sala_payments where session_id=s.id) then raise exception 'Payment already registered' using errcode='22023';end if;
  for v_item in select value from jsonb_array_elements(p_items) loop
    v_person:=coalesce((v_item->>'person_id')::integer,0);
    if v_person<0 or v_person>s.covers then raise exception 'Invalid person' using errcode='22023';end if;
    if v_item ? 'quick_kind' then
      if v_item->>'product_id' is not null then raise exception 'Quick line cannot reference catalog product' using errcode='22023';end if;
      v_payload:=v_payload||jsonb_build_array(v_item);
      v_total:=v_total+(v_item->>'line_total')::numeric;
      continue;
    end if;
    select p.bacco_code into v_code from public.products p where p.id=(v_item->>'product_id')::uuid;
    if not found or v_code is null then raise exception 'Product unavailable or not found' using errcode='22023';end if;
    if v_item->>'unit_price' is null or v_item->>'line_total' is null then raise exception 'Expected prices required' using errcode='22023';end if;
    v_total:=v_total+(v_item->>'line_total')::numeric;
    v_payload:=v_payload||jsonb_build_array(jsonb_build_object('bacco_product_code',v_code,'quantity',v_item->'quantity','unit_price',v_item->'unit_price','line_total',v_item->'line_total','selected_options',coalesce(v_item->'selected_options','[]'::jsonb)));
  end loop;
  v_quote:=private.hw53_quote_staff(v_payload,v_total);
  v_total:=(v_quote->>'total')::numeric;
  insert into public.orders(order_type,table_number,notes,status,payment_status,subtotal,cover_charge,total,assigned_waiter)
  values('dine_in',trim(p_table_number),nullif(trim(p_notes),''),'received','unpaid',v_total,0,v_total,v_user)
  returning id into v_order_id;
  insert into public.sala_session_orders(order_id,session_id) values(v_order_id,s.id);
  for v_item in select value from jsonb_array_elements(v_quote->'items') loop
    v_original:=p_items->v_index;
    if (v_item->>'product_id')::uuid is distinct from (v_original->>'product_id')::uuid then raise exception 'Product mapping changed' using errcode='40001';end if;
    insert into public.order_items(order_id,product_id,product_name,quantity,unit_price,selected_options,notes,line_total,quick_kind)
    values(v_order_id,(v_item->>'product_id')::uuid,v_item->>'catalog_name',(v_item->>'quantity')::integer,(v_item->>'base_price')::numeric,v_item->'selected_options',nullif(trim(v_original->>'notes'),''),(v_item->>'line_total')::numeric,v_item->>'quick_kind') returning id into v_item_id;
    insert into public.sala_item_assignments(order_item_id,session_id,person_number,assigned_by) values(v_item_id,s.id,coalesce((v_original->>'person_id')::integer,0),v_user);
    v_index:=v_index+1;
  end loop;
  insert into public.order_events(order_id,actor_id,event_type,details)
  values(v_order_id,v_user,'sent_to_kitchen',
         jsonb_build_object('table_number',trim(p_table_number),'total',v_total,'items_count',jsonb_array_length(p_items)));
  return v_order_id;
end;
$function$;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION private.hw53_counter_create(p_request uuid,p_items jsonb,p_expected_total numeric,p_notes text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE sid uuid; oid uuid; iid uuid; actor uuid:=auth.uid(); existing private.hw53_counter_requests;
 q jsonb; item jsonb; total numeric; notes_clean text:=nullif(btrim(p_notes),'');
BEGIN
 IF actor IS NULL OR NOT public.staff_has_operation_access('cash','view_orders')
 OR NOT public.staff_has_operation_access('cash','register_payment')
 OR NOT public.staff_has_area_access('bar')
 OR NOT (public.is_homelywood_admin() OR EXISTS(
  SELECT 1 FROM public.staff_operation_permissions WHERE user_id=actor AND area_key='bar' AND operation_key='create_counter_sale' AND can_execute
 )) THEN RAISE EXCEPTION 'Counter sale not authorized' USING errcode='42501'; END IF;
 IF p_request IS NULL OR p_expected_total IS NULL OR p_expected_total<=0 OR length(notes_clean)>500 THEN
  RAISE EXCEPTION 'Invalid counter request' USING errcode='22023';
 END IF;
 -- Serialize identical creation attempts. No duplicate account or preparation order on retry.
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('hw53-counter:'||p_request::text,0));
 SELECT * INTO existing FROM private.hw53_counter_requests WHERE request_id=p_request;
 IF FOUND THEN
  IF existing.actor_id IS DISTINCT FROM actor OR existing.raw_items IS DISTINCT FROM p_items OR
   existing.expected_total IS DISTINCT FROM p_expected_total OR existing.notes IS DISTINCT FROM notes_clean THEN
   RAISE EXCEPTION 'Request identifier already used' USING errcode='22023';
  END IF;
  RETURN jsonb_build_object('session_id',existing.session_id,'order_id',existing.order_id,'total_cents',round(existing.expected_total*100)::bigint);
 END IF;
 -- Use the same price/variant/availability validation as approved dine-in.
 q:=private.hw53_quote_staff(p_items,p_expected_total);
 total:=(q->>'total')::numeric;
 IF total<=0 THEN RAISE EXCEPTION 'Invalid total' USING errcode='22023'; END IF;
 sid:=gen_random_uuid();
 INSERT INTO public.sala_table_sessions(id,table_number,covers,responsible_id,session_kind)
 VALUES(sid,'B-'||sid::text,0,actor,'counter');
 INSERT INTO public.orders(order_type,table_number,notes,status,payment_status,subtotal,cover_charge,total,assigned_waiter)
 VALUES('dine_in','B-'||sid::text,notes_clean,'received','unpaid',total,0,total,actor) RETURNING id INTO oid;
 INSERT INTO public.sala_session_orders(order_id,session_id) VALUES(oid,sid);
 FOR item IN SELECT value FROM jsonb_array_elements(q->'items') LOOP
  INSERT INTO public.order_items(order_id,product_id,product_name,quantity,unit_price,selected_options,line_total,quick_kind)
  VALUES(oid,(item->>'product_id')::uuid,item->>'catalog_name',(item->>'quantity')::integer,(item->>'base_price')::numeric,item->'selected_options',(item->>'line_total')::numeric,item->>'quick_kind') RETURNING id INTO iid;
  INSERT INTO public.sala_item_assignments(order_item_id,session_id,person_number,assigned_by) VALUES(iid,sid,0,actor);
 END LOOP;
 INSERT INTO private.hw53_counter_requests(request_id,session_id,order_id,actor_id,raw_items,expected_total,notes)
 VALUES(p_request,sid,oid,actor,p_items,p_expected_total,notes_clean);
 INSERT INTO public.order_events(order_id,actor_id,event_type,details)
 VALUES(oid,actor,'sent_to_kitchen',jsonb_build_object('source','counter','session_id',sid,'total',total));
 RETURN jsonb_build_object('session_id',sid,'order_id',oid,'total_cents',round(total*100)::bigint);
END $fn$;
-- No public/customer quote change. Cash detail already LEFT JOINs products and totals line snapshots.
-- Generic drinks intentionally have no Bacco product code; operator selects real item manually in Bacco.
-- Required: verify combined mixed order, permission denial, price tampering for catalog foods, generic price override,
-- QR rejection, exact ledger total, retry, Bar-only routing and existing food regression in isolated database.



-- SECTION 16: docs/v5-3/default-table-covers-candidate.sql (blob 36e34d11368b99c27a1d22f5f8937798b3e1dabc)
-- V5.3: default cover selection must be recorded atomically with a physical table opening.
-- Existing sessions and payments are intentionally unchanged. Explicit cover edits remain supported.
-- New people default to chargeable; previous explicit exclusions are preserved.
CREATE FUNCTION private.hw53_default_table_covers() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE old_people integer[]; new_people integer[]; actor uuid; start_person integer;
BEGIN
 IF NEW.session_kind <> 'table' OR NEW.closed_at IS NOT NULL THEN RETURN NEW; END IF;
 IF TG_OP='UPDATE' THEN
   IF NEW.covers<=OLD.covers THEN RETURN NEW; END IF;
   SELECT people INTO old_people FROM public.sala_cover_selection WHERE session_id=NEW.id FOR UPDATE;
   start_person:=CASE WHEN FOUND THEN OLD.covers+1 ELSE 1 END;
 ELSE
   start_person:=1;
 END IF;
 actor:=auth.uid();
 IF actor IS NULL THEN RAISE EXCEPTION 'Authenticated cover actor required' USING ERRCODE='42501'; END IF;
 old_people:=coalesce(old_people,'{}'::integer[]);
 SELECT ARRAY(SELECT DISTINCT x FROM unnest(old_people || ARRAY(SELECT generate_series(start_person,NEW.covers))) x ORDER BY x) INTO new_people;
 INSERT INTO public.sala_cover_selection(session_id,people,updated_by)
 VALUES(NEW.id,new_people,actor)
 ON CONFLICT(session_id) DO UPDATE SET people=excluded.people,revision=public.sala_cover_selection.revision+1,updated_by=excluded.updated_by,updated_at=now();
 INSERT INTO public.sala_cover_audit(session_id,actor_id,before_people,after_people)
 VALUES(NEW.id,actor,old_people,new_people);
 RETURN NEW;
END $fn$;
REVOKE ALL ON FUNCTION private.hw53_default_table_covers() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER hw53_default_table_covers AFTER INSERT OR UPDATE OF covers ON public.sala_table_sessions
FOR EACH ROW EXECUTE FUNCTION private.hw53_default_table_covers();


-- Atomic postcondition before migration commit.
DO $postflight$
BEGIN
 IF (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='public' AND p.proname LIKE 'hw53_%') <> 18 THEN
   RAISE EXCEPTION 'V5.3 release aborted: unexpected public API count';
 END IF;
 IF EXISTS (SELECT 1 FROM public.sala_table_sessions WHERE closed_at IS NULL) THEN
   RAISE EXCEPTION 'V5.3 release aborted: unexpected open sessions';
 END IF;
END;
$postflight$;
