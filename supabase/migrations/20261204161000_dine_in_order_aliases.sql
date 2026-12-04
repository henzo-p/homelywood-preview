-- Optional columns keep all existing sessions, orders and requests readable.
alter table public.sala_table_sessions add column table_alias text
  check (char_length(table_alias) between 1 and 60 and table_alias !~ '[[:cntrl:]]');
grant insert(table_alias) on public.sala_table_sessions to authenticated;
alter table public.orders add column order_alias text
  check (char_length(order_alias) between 1 and 60 and order_alias !~ '[[:cntrl:]]');
alter table private.hw53_dine_requests add column order_alias text
  check (char_length(order_alias) between 1 and 60 and order_alias !~ '[[:cntrl:]]');

create function private.hw53_trim_order_alias(value text)
returns text language sql immutable strict set search_path = ''
as $$ select nullif(regexp_replace(value,'^[[:space:]]+|[[:space:]]+$','','g'),'') $$;
revoke all on function private.hw53_trim_order_alias(text) from public, anon, authenticated;
grant execute on function private.hw53_trim_order_alias(text) to authenticated;

CREATE OR REPLACE FUNCTION public.sala_open_table(p_table_number text, p_covers integer, p_table_alias text)
 RETURNS sala_table_sessions
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare s public.sala_table_sessions; v_alias text;
begin
 if auth.uid() is null or not public.staff_has_operation_access('waiter','view_tables') or not public.staff_has_operation_access('waiter','create_order') then raise exception 'Not authorized' using errcode='42501';end if;
 if p_table_number is null or p_table_number !~ '^[1-9][0-9]{0,3}$' or p_covers is null or p_covers not between 1 and 60 then raise exception 'Invalid table or covers';end if;
 v_alias:=private.hw53_trim_order_alias(p_table_alias);
 if char_length(v_alias)>60 or v_alias ~ '[[:cntrl:]]' then raise exception 'order_alias_invalid' using errcode='22023';end if;
 insert into public.sala_table_sessions(table_number,covers,responsible_id,table_alias)
 values(p_table_number,p_covers,auth.uid(),v_alias)
 on conflict(table_number) where closed_at is null do nothing returning * into s;
 if s.id is null then select * into s from public.sala_table_sessions where table_number=p_table_number and closed_at is null;end if;
 if s.id is null then raise exception 'Session not available';end if;
 return s;
end $function$;
revoke all on function public.sala_open_table(text,integer,text) from public, anon, authenticated;
grant execute on function public.sala_open_table(text,integer,text) to authenticated;

create or replace function public.sala_open_table(p_table_number text,p_covers integer)
returns public.sala_table_sessions language sql set search_path = ''
as $$ select public.sala_open_table(p_table_number,p_covers,null::text) $$;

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
END $function$;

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
END $function$;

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
$function$;

CREATE OR REPLACE FUNCTION private.hw53_inbox(p_session uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE result jsonb;
BEGIN
 if auth.uid() is null or not public.staff_has_operation_access('waiter','view_tables') then raise exception 'Sala operation denied' using errcode='42501';end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',r.id,'session_id',r.session_id,'table_number',s.table_number,'created_at',r.created_at,'notes',r.notes,'order_alias',coalesce(r.order_alias,s.table_alias),'quote',r.quote) order by r.created_at),'[]'::jsonb) into result
 from private.hw53_dine_requests r join public.sala_table_sessions s on s.id=r.session_id
 where r.status='pending' and s.closed_at is null and (p_session is null or s.id=p_session);
 return result;
END $function$;

CREATE OR REPLACE FUNCTION private.hw53_department_queue(p_department text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE result jsonb;
BEGIN
 IF NOT private.hw53_department_allowed(p_department,'view_orders') THEN RAISE EXCEPTION 'Department not authorized' USING errcode='42501'; END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object(
 'id',o.id,'order_number',o.order_number,'table_number',o.table_number,'order_alias',o.order_alias,'order_type',o.order_type,
 'status',d.status,'revision',d.revision,'created_at',o.created_at,'notes',o.notes,
 'items',(SELECT jsonb_agg(jsonb_build_object('product_name',i.product_name,'quantity',i.effective_quantity,'selected_options',i.selected_options,'notes',i.notes,
 'item_id',i.id,'original_quantity',i.quantity,'voided_quantity',i.voided_quantity,
 'void_history',coalesce((select dl.void_history from private.hw56_effective_department_lines dl where dl.order_item_id=i.id and dl.department=p_department),'[]'::jsonb)) ORDER BY i.created_at,i.id)
 FROM private.hw53_item_all_departments x JOIN private.hw56_effective_items i ON i.id=x.order_item_id
 WHERE x.order_id=o.id AND x.department=p_department)
 ) ORDER BY o.created_at DESC,o.id),'[]'::jsonb) INTO result
 FROM private.hw53_department_progress d JOIN public.orders o ON o.id=d.order_id
 JOIN public.sala_session_orders so ON so.order_id=o.id JOIN public.sala_table_sessions s ON s.id=so.session_id
 WHERE d.department=p_department AND d.status<>'voided' AND o.order_type='dine_in' AND o.status IN ('received','accepted','preparing','ready') AND s.closed_at IS NULL;
 RETURN result;
END $function$;

CREATE OR REPLACE FUNCTION private.hw53_cash_detail(p_session uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE b jsonb; lines jsonb; line_cents bigint;
BEGIN
 if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') then raise exception 'Permission denied' using errcode='42501';end if;
 b:=private.sala_payment_summary(p_session);
 SELECT coalesce(jsonb_agg(jsonb_build_object(
 'order_number',o.order_number,'order_alias',o.order_alias,'product_name',i.product_name,'bacco_code',p.bacco_code,
 'quantity',i.effective_quantity,'base_cents',round(i.unit_price*100)::bigint,'line_cents',round(i.effective_line_total*100)::bigint,
 'item_id',i.id,'original_quantity',i.quantity,'voided_quantity',i.voided_quantity,'original_line_cents',round(i.line_total*100)::bigint,
 'options',i.selected_options,'notes',i.notes,'person',a.person_number,'shared_people',a.shared_people
 ) ORDER BY o.order_number,i.created_at,i.id),'[]'::jsonb),coalesce(sum(round(i.effective_line_total*100)::bigint),0)
 INTO lines,line_cents
 FROM public.sala_session_orders so JOIN public.orders o ON o.id=so.order_id
 JOIN private.hw56_effective_items i ON i.order_id=o.id LEFT JOIN public.products p ON p.id=i.product_id
 LEFT JOIN public.sala_item_assignments a ON a.order_item_id=i.id AND a.session_id=so.session_id
 WHERE so.session_id=p_session AND o.status<>'cancelled';
 RETURN jsonb_build_object('bill',b,'lines',lines,'lines_match',line_cents=(b->>'consumption_cents')::bigint,'code_notice','Current catalog codes; not historical code snapshots');
END $function$;
