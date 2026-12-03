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
