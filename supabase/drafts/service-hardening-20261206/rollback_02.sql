-- Stop new post-payment orders, preserving the fixed allocation and already registered orders.
CREATE OR REPLACE FUNCTION private.hw53_join_table(p_qr uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
END $function$
;
CREATE OR REPLACE FUNCTION private.hw53_submit(p_access uuid, p_device uuid, p_request uuid, p_order jsonb, p_items jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE s public.sala_table_sessions; r private.hw53_dine_requests; q jsonb; sid uuid; n text; a text;
BEGIN
 if p_access is null or p_device is null or p_request is null or p_device=p_access or p_device=p_request or p_access=p_request then raise exception 'Invalid request credentials' using errcode='22023';end if;
 if jsonb_typeof(p_order) is distinct from 'object' or p_order->>'order_type' is distinct from 'dine_in' then raise exception 'service_not_enabled' using errcode='22023';end if;
 n:=nullif(btrim(p_order->>'notes'),'');
 if p_order ? 'order_alias' then
  if jsonb_typeof(p_order->'order_alias') is distinct from 'string' then
   raise exception 'order_alias_invalid' using errcode='22023';
  end if;
  a:=private.hw53_trim_order_alias(p_order->>'order_alias');
 elsif n like 'Nome cliente: %' then
  -- Cached clients previously sent the name on the first line of notes.
  a:=private.hw53_trim_order_alias(substr(split_part(n,E'\n',1),15));
 end if;
 if length(n)>1000 or octet_length(p_items::text)>100000 then raise exception 'Request too large' using errcode='22023';end if;
 select session_id into sid from private.hw53_table_access where token=p_access;
 select * into s from public.sala_table_sessions where id=sid for update;
 if not found then raise exception 'Session unavailable' using errcode='22023';end if;
 select * into r from private.hw53_dine_requests where id=p_request;
 if found then
  if r.session_id is distinct from s.id or r.device_token is distinct from p_device or r.customer_id is distinct from auth.uid() or r.raw_items is distinct from p_items or r.notes is distinct from n
    or ((r.order_alias is not null or p_order ? 'order_alias') and r.order_alias is distinct from a)
    or (r.quote->>'total')::numeric is distinct from (p_order->>'total')::numeric then raise exception 'Request identifier already used' using errcode='22023';end if;
  return jsonb_build_object('id',r.id,'status',r.status,'table_number',s.table_number,'total',r.quote->'total');
 end if;
 if a is null then raise exception 'order_alias_required' using errcode='22023';end if;
 if char_length(a)>60 or a ~ '[[:cntrl:]]' then raise exception 'order_alias_invalid' using errcode='22023';end if;
 if s.closed_at is not null then raise exception 'Session closed' using errcode='22023';end if;
 perform private.hw53_assert_unfrozen(s.id);
 if exists(select 1 from public.sala_payments where session_id=s.id) then raise exception 'Payment already registered: contact Sala' using errcode='22023';end if;
 if (select count(*) from private.hw53_dine_requests where session_id=s.id and status='pending')>=20 then raise exception 'Too many pending requests' using errcode='22023';end if;
 q:=private.hw53_quote_dine_in(p_order,p_items);
 insert into private.hw53_dine_requests(id,session_id,device_token,customer_id,raw_items,quote,notes,order_alias) values(p_request,s.id,p_device,auth.uid(),p_items,q,n,a);
 return jsonb_build_object('id',p_request,'status','pending','table_number',s.table_number,'total',q->'total');
END $function$
;
CREATE OR REPLACE FUNCTION private.hw53_resolve(p_request uuid, p_revision bigint, p_action text, p_person integer, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
 insert into public.orders(order_type,table_number,customer_id,notes,status,payment_status,subtotal,cover_charge,total,assigned_waiter,order_alias)
 values('dine_in',s.table_number,r.customer_id,r.notes,'received','unpaid',(q->>'total')::numeric,0,(q->>'total')::numeric,auth.uid(),coalesce(r.order_alias,s.table_alias)) returning id into oid;
 insert into public.sala_session_orders(order_id,session_id) values(oid,s.id);
 for item in select value from jsonb_array_elements(q->'items') loop
  insert into public.order_items(order_id,product_id,product_name,quantity,unit_price,selected_options,line_total)
  values(oid,(item->>'product_id')::uuid,item->>'catalog_name',(item->>'quantity')::int,(item->>'base_price')::numeric,item->'selected_options',(item->>'line_total')::numeric) returning id into iid;
  insert into public.sala_item_assignments(order_item_id,session_id,person_number,assigned_by) values(iid,s.id,p_person,auth.uid());
 end loop;
 insert into public.order_events(order_id,actor_id,event_type,details) values(oid,auth.uid(),'sent_to_kitchen',jsonb_build_object('source','customer_approved','request_id',r.id,'session_id',s.id,'person',p_person));
 update private.hw53_dine_requests set status='approved',order_id=oid,resolved_by=auth.uid(),resolved_at=now(),resolution_note=reason,assignment=p_person where id=r.id;
 return jsonb_build_object('id',r.id,'status','approved','order_id',oid);
END $function$
;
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
  insert into public.orders(order_type,table_number,notes,status,payment_status,subtotal,cover_charge,total,assigned_waiter,order_alias)
  values('dine_in',trim(p_table_number),nullif(trim(p_notes),''),'received','unpaid',v_total,0,v_total,v_user,s.table_alias)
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
$function$
;
CREATE OR REPLACE FUNCTION public.hw_guest_open_status(p_qr uuid, p_device uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE n text; sid uuid; result text:='closed';
BEGIN
 SELECT table_number INTO n FROM private.hw53_qr_registry WHERE qr_key=p_qr;
 IF NOT FOUND OR p_device IS NULL OR p_device=p_qr THEN RETURN jsonb_build_object('state','invalid'); END IF;
 SELECT id INTO sid FROM public.sala_table_sessions WHERE table_number=n AND closed_at IS NULL;
 IF sid IS NOT NULL THEN
  IF EXISTS(SELECT 1 FROM private.hw53_checkout_reservations WHERE session_id=sid AND state='reserved')
   OR EXISTS(SELECT 1 FROM public.sala_payments WHERE session_id=sid)
   OR NOT EXISTS(SELECT 1 FROM private.hw53_table_access WHERE session_id=sid) THEN result:='unavailable'; ELSE result:='open'; END IF;
 ELSIF EXISTS(SELECT 1 FROM private.hw_guest_open_batches b JOIN private.hw_guest_open_drafts d ON d.batch_id=b.id
  WHERE b.table_number=n AND b.expires_at>now() AND d.device=p_device
  AND NOT EXISTS(SELECT 1 FROM public.sala_table_sessions s WHERE s.table_number=n AND s.opened_at>=b.created_at))
 THEN result:='waiting';
 END IF;
 RETURN jsonb_build_object('state',result);
END
$function$
;
CREATE OR REPLACE FUNCTION private.hw_people_inbox(p_session uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE entries jsonb; result jsonb;
BEGIN
 entries:=private.hw53_inbox(p_session);
 SELECT coalesce(jsonb_agg(x.entry||jsonb_build_object(
   'cover_count',s.covers,
   'suggested_person',CASE WHEN p.device_token IS NULL THEN f.seat WHEN p.customer_id IS NOT DISTINCT FROM r.customer_id THEN p.person_number ELSE NULL END,
   'suggested_label',CASE WHEN p.customer_id IS NOT DISTINCT FROM r.customer_id THEN p.display_name ELSE NULL END,
   'capacity_full',p.device_token IS NULL AND f.seat IS NULL,
   'can_add_cover',p.device_token IS NULL AND f.seat IS NULL AND s.covers<60
     AND coalesce(public.staff_has_operation_access('waiter','edit_order'),false)
     AND (s.responsible_id=auth.uid() OR coalesce(public.is_homelywood_manager(),false))
 ) ORDER BY x.ord),'[]'::jsonb) INTO result
 FROM jsonb_array_elements(entries) WITH ORDINALITY AS x(entry,ord)
 JOIN private.hw53_dine_requests r ON r.id=(x.entry->>'id')::uuid
 JOIN public.sala_table_sessions s ON s.id=r.session_id AND s.closed_at IS NULL
 LEFT JOIN private.hw_people_links_v1 p ON p.session_id=s.id AND p.device_token=r.device_token
 LEFT JOIN LATERAL (
   SELECT gs.n seat FROM generate_series(1,s.covers) AS gs(n)
   WHERE NOT EXISTS(SELECT 1 FROM private.hw_people_links_v1 a WHERE a.session_id=s.id AND a.person_number=gs.n)
      AND NOT EXISTS(SELECT 1 FROM public.sala_item_assignments a WHERE a.session_id=s.id AND a.person_number=gs.n)
   ORDER BY gs.n LIMIT 1
 ) f ON true;
 RETURN result;
END
$function$
;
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
end $function$
;