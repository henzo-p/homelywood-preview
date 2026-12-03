-- V5.4 draft. Isolated test only; no historical backfill.
CREATE OR REPLACE FUNCTION private.hw54_bill_internal(p_session uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY INVOKER
 SET search_path TO ''
AS $function$
declare s public.sala_table_sessions; result jsonb;
begin

select * into s from public.sala_table_sessions where id=p_session;
if s.id is null then raise exception 'Session unavailable';end if;
with linked as (
 select o.id,o.total,o.payment_status,o.cover_charge from public.sala_session_orders so join public.orders o on o.id=so.order_id where so.session_id=s.id and o.status<>'cancelled'
), lines as (
 select i.id,round(i.line_total*100)::bigint cents,a.person_number,coalesce(a.shared_people,'{}'::integer[]) shared
 from linked l join public.order_items i on i.order_id=l.id left join public.sala_item_assignments a on a.order_item_id=i.id and a.session_id=s.id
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
 (select coalesce(sum(round(total*100)::bigint),0) from linked) order_cents
)
select jsonb_build_object('session_id',s.id,'table_number',s.table_number,'session_revision',s.revision,'closed_at',s.closed_at,'person_count',s.covers,'cover_revision',coalesce((select revision from public.sala_cover_selection where session_id=s.id),0),'people',t.people,'consumption_cents',t.consumption_cents,'cover_cents',t.cover_cents,'total_cents',t.consumption_cents+t.cover_cents,'unlinked_orders',i.unlinked_orders,'missing_assignments',i.missing_assignments,'legacy_payment_orders',i.legacy_payment_orders,'legacy_cover_orders',i.legacy_cover_orders,'order_total_mismatch',i.order_cents<>t.consumption_cents,'reconciliation_required',i.unlinked_orders>0 or i.missing_assignments>0 or i.legacy_payment_orders>0 or i.legacy_cover_orders>0 or i.order_cents<>t.consumption_cents,'payment_enabled',false) into result from totals t cross join issues i;
return result;
end $function$;

CREATE OR REPLACE FUNCTION private.hw54_payment_summary_internal(p_session uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY INVOKER
 SET search_path TO ''
AS $function$
declare b jsonb; paid bigint; total bigint; persons jsonb; general_paid bigint;
begin
b:=private.hw54_bill_internal(p_session);
select coalesce(sum(amount_cents),0)::bigint into paid from public.sala_payments where session_id=p_session;
total:=(b->>'total_cents')::bigint;
select coalesce(sum(amount_cents),0)::bigint into general_paid from public.sala_payments where session_id=p_session and person_number is null;
with person_rows as (
select x, (x->>'person')::integer as person, (x->>'total_cents')::bigint as gross,
coalesce((select sum(amount_cents) from public.sala_payments p where p.session_id=p_session and p.person_number=(x->>'person')::integer),0)::bigint as direct_paid
from jsonb_array_elements(b->'people') x
), allocated as (
select *, least(greatest(gross-direct_paid,0), greatest(general_paid-coalesce(sum(greatest(gross-direct_paid,0)) over(order by case when person=0 then 2147483647 else person end rows between unbounded preceding and 1 preceding),0),0))::bigint general_share from person_rows
)
select jsonb_agg(x||jsonb_build_object('paid_cents',direct_paid+general_share,'direct_paid_cents',direct_paid,'general_paid_cents',general_share,'remaining_cents',greatest(gross-direct_paid-general_share,0)) order by person) into persons from allocated;
b:=b||jsonb_build_object('people',persons,'general_paid_cents',general_paid);
return b||jsonb_build_object('paid_cents',paid,'remaining_cents',greatest(total-paid,0),'overpaid_cents',greatest(paid-total,0),'payment_enabled', (b->>'closed_at') is null and not (b->>'reconciliation_required')::boolean and total>paid and public.staff_has_operation_access('cash','view_orders') and public.staff_has_operation_access('cash','register_payment'));
end $function$;

CREATE OR REPLACE FUNCTION private.hw54_try_auto_close(p_session uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY INVOKER SET search_path TO '' AS $function$
DECLARE s public.sala_table_sessions; b jsonb;
BEGIN
 IF auth.uid() IS NULL THEN RETURN false; END IF;
 SELECT * INTO s FROM public.sala_table_sessions WHERE id=p_session FOR UPDATE;
 IF NOT FOUND OR s.closed_at IS NOT NULL OR s.session_kind IS DISTINCT FROM 'table' THEN RETURN false; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.sala_payments WHERE session_id=p_session AND amount_cents>0) THEN RETURN false; END IF;
 IF EXISTS(SELECT 1 FROM private.hw53_checkout_reservations WHERE session_id=p_session AND state='reserved')
 OR EXISTS(SELECT 1 FROM private.hw53_dine_requests WHERE session_id=p_session AND status='pending')
 OR EXISTS(SELECT 1 FROM public.sala_transfer_requests WHERE session_id=p_session AND status='pending') THEN RETURN false; END IF;
 PERFORM o.id FROM public.orders o JOIN public.sala_session_orders so ON so.order_id=o.id WHERE so.session_id=p_session ORDER BY o.id FOR UPDATE OF o;
 IF EXISTS(SELECT 1 FROM public.sala_session_orders so JOIN public.orders o ON o.id=so.order_id WHERE so.session_id=p_session AND o.status NOT IN ('ready','completed','cancelled')) THEN RETURN false; END IF;
 IF EXISTS(SELECT 1 FROM public.sala_roman_plans rp JOIN public.sala_roman_shares rs ON rs.plan_id=rp.id WHERE rp.session_id=p_session AND rp.cancelled_at IS NULL AND rs.amount_cents>0 AND rs.payment_id IS NULL) THEN RETURN false; END IF;
 b:=private.hw54_payment_summary_internal(p_session);
 IF coalesce((b->>'reconciliation_required')::boolean,true) OR (b->>'remaining_cents')::bigint IS DISTINCT FROM 0 OR (b->>'overpaid_cents')::bigint IS DISTINCT FROM 0 OR coalesce((b->>'paid_cents')::bigint,0)<=0 OR (b->>'total_cents')::bigint IS DISTINCT FROM (b->>'paid_cents')::bigint THEN RETURN false; END IF;
 INSERT INTO public.sala_closure_audit(session_id,actor_id,bill_snapshot) VALUES(p_session,auth.uid(),b||jsonb_build_object('closure_mode','automatic'));
 UPDATE public.sala_table_sessions SET closed_at=now(),updated_at=now(),revision=revision+1 WHERE id=p_session;
 WITH finished AS (
 UPDATE public.orders o SET status='completed',updated_at=now() FROM public.sala_session_orders so WHERE so.session_id=p_session AND so.order_id=o.id AND o.status='ready' RETURNING o.id)
 INSERT INTO public.order_events(order_id,actor_id,event_type,details) SELECT id,auth.uid(),'status_changed',jsonb_build_object('from','ready','to','completed','reason','table_auto_closed','session_id',p_session) FROM finished;
 RETURN true;
EXCEPTION WHEN OTHERS THEN
 RAISE WARNING 'HW54 automatic closure requires review (SQLSTATE %)', SQLSTATE;
 RETURN false;
END $function$;

REVOKE ALL ON FUNCTION private.hw54_bill_internal(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.hw54_payment_summary_internal(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.hw54_try_auto_close(uuid) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.sala_bill(p_session uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
BEGIN
if auth.uid() is null or not (public.staff_has_operation_access('waiter','view_tables') or public.staff_has_operation_access('cash','view_orders')) then raise exception 'Permission denied' using errcode='42501';end if;
RETURN private.hw54_bill_internal(p_session);
END $function$;

CREATE OR REPLACE FUNCTION private.sala_payment_summary(p_session uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
BEGIN
if auth.uid() is null or not (public.staff_has_operation_access('waiter','view_tables') or public.staff_has_operation_access('cash','view_orders')) then raise exception 'Permission denied' using errcode='42501';end if;
RETURN private.hw54_payment_summary_internal(p_session);
END $function$;

CREATE OR REPLACE FUNCTION private.sala_register_allocated_payment(p_session uuid,p_request uuid,p_amount bigint,p_method text,p_expected_total bigint,p_expected_paid bigint,p_person integer) RETURNS public.sala_payments LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE r public.sala_payments;
BEGIN
 SELECT * INTO r FROM private.sala_register_payment_core(p_session,p_request,p_amount,p_method,p_expected_total,p_expected_paid,p_person,NULL);
 PERFORM private.hw54_try_auto_close(p_session);
 RETURN r;
END $function$;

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
 if r.request_id=p_request and r.method=p_method and r.actor_id=auth.uid() then PERFORM private.hw54_try_auto_close(s.id); return r;end if;
 raise exception 'Share already paid';end if;
 b:=private.sala_payment_summary(s.id);
 select plan.paid_before_cents+coalesce(sum(amount_cents) filter(where payment_id is not null),0) into expected from public.sala_roman_shares where plan_id=p_plan;
 if (b->>'paid_cents')::bigint<>expected or (b->>'total_cents')::bigint<>plan.total_cents+plan.paid_before_cents then raise exception 'Roman plan no longer matches bill' using errcode='40001';end if;
 select * into r from private.sala_register_payment_core(s.id,p_request,share.amount_cents,p_method,(b->>'total_cents')::bigint,expected,null,p_plan);
 if exists(select 1 from public.sala_roman_shares where payment_id=r.id) then raise exception 'Payment already allocated';end if;
 update public.sala_roman_shares set payment_id=r.id where plan_id=p_plan and person_number=p_person;
 PERFORM private.hw54_try_auto_close(s.id);
 return r;
end $function$;

CREATE OR REPLACE FUNCTION private.hw53_department_advance(p_order uuid, p_department text, p_revision bigint, p_status text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE sid uuid; s public.sala_table_sessions; o public.orders; d private.hw53_department_progress; combined text;
BEGIN
 IF NOT private.hw53_department_allowed(p_department,'view_orders') OR NOT private.hw53_department_allowed(p_department,'update_order_status') THEN RAISE EXCEPTION 'Department operation not authorized' USING errcode='42501'; END IF;
 IF p_revision IS NULL OR p_status IS NULL OR p_status NOT IN ('accepted','preparing','ready') THEN RAISE EXCEPTION 'Invalid transition' USING errcode='22023'; END IF;
 SELECT session_id INTO sid FROM public.sala_session_orders WHERE order_id=p_order;
 SELECT * INTO s FROM public.sala_table_sessions WHERE id=sid FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Session unavailable' USING errcode='22023'; END IF;
 SELECT * INTO o FROM public.orders WHERE id=p_order AND order_type='dine_in' FOR UPDATE;
 IF NOT FOUND OR (o.status NOT IN ('received','accepted','preparing','ready') AND NOT (s.closed_at IS NOT NULL AND o.status='completed')) THEN RAISE EXCEPTION 'Order unavailable' USING errcode='22023'; END IF;
 SELECT * INTO d FROM private.hw53_department_progress WHERE order_id=p_order AND department=p_department FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Department unavailable' USING errcode='22023'; END IF;
 IF d.status=p_status AND d.revision=p_revision+1 THEN RETURN jsonb_build_object('status',d.status,'revision',d.revision,'order_status',o.status); END IF;
 IF s.closed_at IS NOT NULL THEN RAISE EXCEPTION 'Session unavailable' USING errcode='22023'; END IF;
 IF d.revision IS DISTINCT FROM p_revision THEN RAISE EXCEPTION 'Department changed; refresh' USING errcode='40001'; END IF;
 IF NOT ((d.status='received' AND p_status='accepted') OR (d.status='accepted' AND p_status='preparing') OR (d.status='preparing' AND p_status='ready')) THEN RAISE EXCEPTION 'Invalid department transition' USING errcode='22023'; END IF;
 UPDATE private.hw53_department_progress SET status=p_status,revision=revision+1,actor_id=auth.uid(),updated_at=now()
 WHERE order_id=p_order AND department=p_department RETURNING * INTO d;
 SELECT private.hw53_aggregate_department_state(array_agg(status)) INTO combined FROM private.hw53_department_progress WHERE order_id=p_order;
 IF combined IS NULL THEN RAISE EXCEPTION 'Department state invalid' USING errcode='22023'; END IF;
 UPDATE public.orders SET status=combined,updated_at=now() WHERE id=p_order;
 INSERT INTO public.order_events(order_id,actor_id,event_type,details)
 VALUES(p_order,auth.uid(),'status_changed',jsonb_build_object('department',p_department,'department_status',p_status,'from',o.status,'to',combined,'department_revision',d.revision));
 IF p_status='ready' AND private.hw54_try_auto_close(s.id) THEN combined:='completed'; END IF;
 RETURN jsonb_build_object('status',d.status,'revision',d.revision,'order_status',combined);
END $function$;

CREATE OR REPLACE FUNCTION private.sala_resolve_transfer(p_request_id uuid, p_action text)
 RETURNS sala_transfer_requests
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s public.sala_table_sessions; r public.sala_transfer_requests; sid uuid;
begin
 if auth.uid() is null or not public.staff_has_operation_access('waiter','view_tables') or not public.staff_has_operation_access('waiter','edit_order') then raise exception 'Not authorized' using errcode='42501';end if;
 select session_id into sid from public.sala_transfer_requests where id=p_request_id and (from_id=auth.uid() or to_id=auth.uid());
 if sid is null then raise exception 'Request unavailable' using errcode='42501';end if;
 select * into s from public.sala_table_sessions where id=sid for update;
 select * into r from public.sala_transfer_requests where id=p_request_id for update;
 if r.status<>'pending' then raise exception 'Already resolved';end if;
 if not ((p_action in ('accepted','rejected') and r.to_id=auth.uid()) or (p_action='cancelled' and r.from_id=auth.uid())) then raise exception 'Not authorized' using errcode='42501';end if;
 if p_action='accepted' then
 if s.closed_at is not null or s.responsible_id<>r.from_id or not private.sala_eligible_operator(r.to_id) then raise exception 'Session changed';end if;
 update public.sala_table_sessions set responsible_id=r.to_id,revision=revision+1,updated_at=now() where id=s.id;
 end if;
 update public.sala_transfer_requests set status=p_action,resolved_at=now() where id=r.id returning * into r;
 PERFORM private.hw54_try_auto_close(s.id);
 return r;
end $function$;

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
  PERFORM private.hw54_try_auto_close(s.id);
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
END $function$;

CREATE OR REPLACE FUNCTION private.hw53_cancel_reservation(p_session uuid, p_request uuid, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
 PERFORM private.hw54_try_auto_close(p_session);
 return jsonb_build_object('state','cancelled','request_id',r.request_id);
END $function$;
