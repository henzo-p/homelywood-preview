CREATE OR REPLACE FUNCTION private.hw_calculate_sala_bill(p_session uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s public.sala_table_sessions; result jsonb;
begin

select * into s from public.sala_table_sessions where id=p_session;
if s.id is null then raise exception 'Session unavailable';end if;
with linked as (
 select o.id,o.total,o.payment_status,o.cover_charge from public.sala_session_orders so join public.orders o on o.id=so.order_id where so.session_id=s.id and o.status<>'cancelled'
), lines as (
 select i.id,round(i.effective_line_total*100)::bigint cents,a.person_number,coalesce(a.shared_people,'{}'::integer[]) shared
 from linked l join private.hw56_effective_items i on i.order_id=l.id left join public.sala_item_assignments a on a.order_item_id=i.id and a.session_id=s.id
), allocation as (
 select coalesce(person_number,0) person,cents from lines where cardinality(shared)=0
 union all
 select x.person, (l.cents/cardinality(l.shared)) + case when x.ord<=mod(l.cents,cardinality(l.shared)) then 1 else 0 end from lines l cross join lateral unnest(l.shared) with ordinality as x(person,ord) where cardinality(l.shared)>0
), cover as (
 select coalesce((select people from public.sala_cover_selection where session_id=s.id),'{}'::integer[]) people
), person_totals as (
 select n person,coalesce((select sum(a.cents) from allocation a where a.person=n),0)::bigint consumption_cents,case when n=any(c.people) then 150 else 0 end cover_cents
 from generate_series(0,s.covers) n cross join cover c
), totals as (
 select coalesce(sum(consumption_cents),0)::bigint consumption_cents,coalesce(sum(cover_cents),0)::bigint cover_cents,jsonb_agg(jsonb_build_object('person',person,'consumption_cents',consumption_cents,'cover_cents',cover_cents,'total_cents',consumption_cents+cover_cents) order by person) people from person_totals
), issues as (
 select
 (select count(*) from public.orders o where o.order_type='dine_in' and o.table_number=s.table_number and o.status not in ('cancelled','completed') and not exists(select 1 from public.sala_session_orders so where so.order_id=o.id)) unlinked_orders,
 (select count(*) from lines where person_number is null) missing_assignments,
 (select count(*) from linked where payment_status is distinct from 'unpaid') legacy_payment_orders,
 (select count(*) from linked where cover_charge<>0) legacy_cover_orders,
 (select coalesce(sum(round(total*100)::bigint),0) from linked) - coalesce((select sum(void_cents) from private.hw56_effective_order_totals where session_id=s.id),0) order_cents,
 coalesce((select projection_mismatch from private.hw56_session_projection where session_id=s.id),true) projection_mismatch
)
select jsonb_build_object('session_id',s.id,'table_number',s.table_number,'session_revision',s.revision,'closed_at',s.closed_at,'person_count',s.covers,'cover_revision',coalesce((select revision from public.sala_cover_selection where session_id=s.id),0),'people',t.people,'consumption_cents',t.consumption_cents,'cover_cents',t.cover_cents,'total_cents',t.consumption_cents+t.cover_cents,'unlinked_orders',i.unlinked_orders,'missing_assignments',i.missing_assignments,'legacy_payment_orders',i.legacy_payment_orders,'legacy_cover_orders',i.legacy_cover_orders,'order_total_mismatch',i.order_cents<>t.consumption_cents or i.projection_mismatch,'reconciliation_required',i.unlinked_orders>0 or i.missing_assignments>0 or i.legacy_payment_orders>0 or i.legacy_cover_orders>0 or i.order_cents<>t.consumption_cents or i.projection_mismatch,'payment_enabled',false) into result from totals t cross join issues i;
return result;
end $function$
;
REVOKE ALL ON FUNCTION private.hw_calculate_sala_bill(uuid) FROM PUBLIC, anon, authenticated;
CREATE TABLE private.hw_confirmed_general_shares (
 session_id uuid NOT NULL REFERENCES public.sala_table_sessions(id) ON DELETE CASCADE,
 person_number integer NOT NULL CHECK (person_number >= 0),
 amount_cents bigint NOT NULL CHECK (amount_cents > 0),
 PRIMARY KEY(session_id,person_number)
);
CREATE TABLE private.hw_validated_order_appends (
 session_id uuid NOT NULL,
 order_id uuid PRIMARY KEY
);
ALTER TABLE private.hw_confirmed_general_shares ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.hw_validated_order_appends ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.hw_confirmed_general_shares, private.hw_validated_order_appends FROM PUBLIC, anon, authenticated;

CREATE FUNCTION private.hw_table_order_block(p_session uuid) RETURNS text
LANGUAGE plpgsql STABLE SET search_path TO '' AS $fn$
DECLARE b jsonb; paid bigint; total bigint;
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.sala_table_sessions WHERE id=p_session AND closed_at IS NULL)
 THEN RETURN 'Session unavailable'; END IF;
 IF EXISTS(SELECT 1 FROM private.hw53_checkout_reservations WHERE session_id=p_session AND state='reserved')
 THEN RETURN 'Checkout reserved: contact cash desk'; END IF;
 IF EXISTS(SELECT 1 FROM public.sala_roman_plans WHERE session_id=p_session AND cancelled_at IS NULL)
 THEN RETURN 'Active Roman plan: contact Sala'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.sala_payments WHERE session_id=p_session) THEN RETURN NULL; END IF;
 -- Only a decision is returned to the QR endpoints; no bill fields or allocations leave this private function.
 b:=private.hw_calculate_sala_bill(p_session);
 SELECT coalesce(sum(amount_cents),0)::bigint INTO paid FROM public.sala_payments WHERE session_id=p_session;
 total:=(b->>'total_cents')::bigint;
 IF coalesce((b->>'reconciliation_required')::boolean,true) OR total IS NULL OR paid>total
    OR EXISTS(SELECT 1 FROM jsonb_array_elements(b->'people') x
      WHERE (x->>'total_cents')::bigint < coalesce((SELECT sum(p.amount_cents) FROM public.sala_payments p
        WHERE p.session_id=p_session AND p.person_number=(x->>'person')::int),0))
 THEN RETURN 'Bill requires reconciliation: contact cash desk'; END IF;
 IF total<=paid THEN RETURN 'Table already settled: contact Sala'; END IF;
 RETURN NULL;
END
$fn$;

CREATE FUNCTION private.hw_assert_table_accepts_order(p_session uuid) RETURNS void
LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE why text;
BEGIN
 PERFORM 1 FROM public.sala_table_sessions WHERE id=p_session FOR UPDATE;
 why:=private.hw_table_order_block(p_session);
 IF why IS NOT NULL THEN RAISE EXCEPTION '%',why USING ERRCODE='22023'; END IF;
END
$fn$;

CREATE FUNCTION private.hw_keep_general_payment_shares(p_session uuid) RETURNS void
LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE b jsonb; assigned bigint;
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.sala_payments WHERE session_id=p_session AND person_number IS NULL) THEN RETURN; END IF;
 b:=private.sala_payment_summary(p_session);
 SELECT coalesce(sum((x->>'general_paid_cents')::bigint),0) INTO assigned FROM jsonb_array_elements(b->'people') x;
 IF assigned IS DISTINCT FROM (b->>'general_paid_cents')::bigint THEN
   RAISE EXCEPTION 'Bill requires reconciliation: contact cash desk' USING ERRCODE='22023';
 END IF;
 INSERT INTO private.hw_confirmed_general_shares(session_id,person_number,amount_cents)
 SELECT p_session,(x->>'person')::int,(x->>'general_paid_cents')::bigint FROM jsonb_array_elements(b->'people') x
 WHERE (x->>'general_paid_cents')::bigint>0
 ON CONFLICT(session_id,person_number) DO UPDATE SET amount_cents=excluded.amount_cents;
END
$fn$;

CREATE FUNCTION private.hw_link_validated_new_order(p_session uuid,p_order uuid) RETURNS void
LANGUAGE plpgsql SET search_path TO '' AS $fn$
BEGIN
 IF EXISTS(SELECT 1 FROM public.sala_payments WHERE session_id=p_session) THEN
   INSERT INTO private.hw_validated_order_appends(session_id,order_id) VALUES(p_session,p_order);
 END IF;
 INSERT INTO public.sala_session_orders(session_id,order_id) VALUES(p_session,p_order);
 DELETE FROM private.hw_validated_order_appends WHERE session_id=p_session AND order_id=p_order;
END
$fn$;
REVOKE ALL ON FUNCTION private.hw_table_order_block(uuid), private.hw_assert_table_accepts_order(uuid), private.hw_keep_general_payment_shares(uuid), private.hw_link_validated_new_order(uuid,uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.sala_bill(p_session uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
if auth.uid() is null or not (public.staff_has_operation_access('waiter','view_tables') or public.staff_has_operation_access('cash','view_orders')) then raise exception 'Permission denied' using errcode='42501';end if;
return private.hw_calculate_sala_bill(p_session);
end;
$function$;
CREATE OR REPLACE FUNCTION private.sala_payment_summary(p_session uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare b jsonb; paid bigint; total bigint; persons jsonb; general_paid bigint; fixed_total bigint;
begin
b:=private.sala_bill(p_session);
select coalesce(sum(amount_cents),0)::bigint into paid from public.sala_payments where session_id=p_session;
total:=(b->>'total_cents')::bigint;
select coalesce(sum(amount_cents),0)::bigint into general_paid from public.sala_payments where session_id=p_session and person_number is null;
select coalesce(sum(amount_cents),0)::bigint into fixed_total from private.hw_confirmed_general_shares where session_id=p_session;
with person_rows as (
select x, (x->>'person')::integer as person, (x->>'total_cents')::bigint as gross,
coalesce((select amount_cents from private.hw_confirmed_general_shares g where g.session_id=p_session and g.person_number=(x->>'person')::integer),0)::bigint as fixed_share,
coalesce((select sum(amount_cents) from public.sala_payments p where p.session_id=p_session and p.person_number=(x->>'person')::integer),0)::bigint as direct_paid
from jsonb_array_elements(b->'people') x
), allocated as (
select *, fixed_share+least(greatest(gross-direct_paid-fixed_share,0), greatest(general_paid-fixed_total-coalesce(sum(greatest(gross-direct_paid-fixed_share,0)) over(order by case when person=0 then 2147483647 else person end rows between unbounded preceding and 1 preceding),0),0))::bigint general_share from person_rows
)
select jsonb_agg(x||jsonb_build_object('paid_cents',direct_paid+general_share,'direct_paid_cents',direct_paid,'general_paid_cents',general_share,'remaining_cents',greatest(gross-direct_paid-general_share,0)) order by person) into persons from allocated;
b:=b||jsonb_build_object('people',persons,'general_paid_cents',general_paid);
return b||jsonb_build_object('paid_cents',paid,'remaining_cents',greatest(total-paid,0),'overpaid_cents',greatest(paid-total,0),'pending_void_notices',(select count(*) from private.hw56_void_notices n where n.session_id=p_session and n.acknowledged_at is null),'payment_enabled', not exists(select 1 from private.hw56_void_notices n where n.session_id=p_session and n.acknowledged_at is null) and (b->>'closed_at') is null and not (b->>'reconciliation_required')::boolean and total>paid and public.staff_has_operation_access('cash','view_orders') and public.staff_has_operation_access('cash','register_payment'));
end $function$
;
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
 perform private.hw_assert_table_accepts_order(s.id);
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
 perform private.hw_assert_table_accepts_order(s.id);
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
 perform private.hw_assert_table_accepts_order(s.id);
 q:=private.hw53_quote_dine_in(jsonb_build_object('order_type','dine_in','total',r.quote->'total'),r.raw_items);
 if q is distinct from r.quote then raise exception 'Price or product changed: reject and request a new order' using errcode='22023';end if;
 perform private.hw_keep_general_payment_shares(s.id);
  insert into public.orders(order_type,table_number,customer_id,notes,status,payment_status,subtotal,cover_charge,total,assigned_waiter,order_alias)
 values('dine_in',s.table_number,r.customer_id,r.notes,'received','unpaid',(q->>'total')::numeric,0,(q->>'total')::numeric,auth.uid(),coalesce(r.order_alias,s.table_alias)) returning id into oid;
 perform private.hw_link_validated_new_order(s.id,oid);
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

  perform private.hw_assert_table_accepts_order(s.id);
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
  perform private.hw_keep_general_payment_shares(s.id);
  insert into public.orders(order_type,table_number,notes,status,payment_status,subtotal,cover_charge,total,assigned_waiter,order_alias)
  values('dine_in',trim(p_table_number),nullif(trim(p_notes),''),'received','unpaid',v_total,0,v_total,v_user,s.table_alias)
  returning id into v_order_id;
  perform private.hw_link_validated_new_order(s.id,v_order_id);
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
  IF private.hw_table_order_block(sid) IS NOT NULL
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
     AND NOT EXISTS(SELECT 1 FROM public.sala_payments pay WHERE pay.session_id=s.id)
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
if exists(select 1 from public.sala_payments where session_id=sid) then
 if TG_TABLE_SCHEMA='public' AND TG_TABLE_NAME='sala_session_orders' AND TG_OP='INSERT' then
   if exists(select 1 from private.hw_validated_order_appends x where x.session_id=sid and x.order_id=new.order_id) then return new; end if;
 end if;
 raise exception 'Payment recorded: accounting adjustment required';
end if;
if TG_OP='DELETE' then return old;else return new;end if;
end $function$
;