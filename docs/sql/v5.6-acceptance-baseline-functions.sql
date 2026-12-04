-- Acceptance branch baseline function backups. Do not execute blindly; only after verifying no persisted voids.
CREATE OR REPLACE FUNCTION private.hw53_aggregate_department_state(p_states text[])
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
 SELECT CASE
 WHEN coalesce(cardinality(p_states),0)=0 OR EXISTS(SELECT 1 FROM unnest(p_states) s WHERE s IS NULL OR s NOT IN ('received','accepted','preparing','ready')) THEN NULL
 WHEN 'received'=ANY(p_states) THEN 'received'
 WHEN 'accepted'=ANY(p_states) THEN 'accepted'
 WHEN 'preparing'=ANY(p_states) THEN 'preparing'
 ELSE 'ready' END
$function$
;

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
END $function$
;

CREATE OR REPLACE FUNCTION private.hw54_bill_internal(p_session uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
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
end $function$
;

CREATE OR REPLACE FUNCTION private.hw54_payment_summary_internal(p_session uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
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
end $function$
;

CREATE OR REPLACE FUNCTION private.hw54_try_auto_close(p_session uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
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
END $function$
;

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
end $function$
;
