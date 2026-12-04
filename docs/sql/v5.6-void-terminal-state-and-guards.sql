-- STAGING ONLY. Explicit terminal state after department acknowledgement; never mark voided food ready.
alter table private.hw53_department_progress drop constraint hw53_department_progress_status_check;
alter table private.hw53_department_progress add constraint hw53_department_progress_status_check check(status in ('received','accepted','preparing','ready','voided'));
CREATE OR REPLACE FUNCTION private.hw53_aggregate_department_state(p_states text[])
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
 SELECT CASE
 WHEN coalesce(cardinality(p_states),0)=0 OR EXISTS(SELECT 1 FROM unnest(p_states) s WHERE s IS NULL OR s NOT IN ('received','accepted','preparing','ready','voided')) THEN NULL
 WHEN 'received'=ANY(p_states) THEN 'received'
 WHEN 'accepted'=ANY(p_states) THEN 'accepted'
 WHEN 'preparing'=ANY(p_states) THEN 'preparing'
 WHEN 'ready'=ANY(p_states) THEN 'ready'
 ELSE 'cancelled' END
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
 IF NOT FOUND OR s.closed_at IS NOT NULL THEN RAISE EXCEPTION 'Session unavailable' USING errcode='22023'; END IF;
 SELECT * INTO o FROM public.orders WHERE id=p_order AND order_type='dine_in' FOR UPDATE;
 IF NOT FOUND OR o.status NOT IN ('received','accepted','preparing','ready') THEN RAISE EXCEPTION 'Order unavailable' USING errcode='22023'; END IF;
 SELECT * INTO d FROM private.hw53_department_progress WHERE order_id=p_order AND department=p_department FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Department unavailable' USING errcode='22023'; END IF;
 IF d.status=p_status AND d.revision=p_revision+1 THEN RETURN jsonb_build_object('status',d.status,'revision',d.revision,'order_status',o.status); END IF;
 IF exists(select 1 from private.hw56_void_notices n where n.order_id=p_order and n.department=p_department and n.acknowledged_at is null) then raise exception 'Pending void notices: acknowledge first' using errcode='22023';end if;
 IF d.status='voided' OR NOT EXISTS(select 1 from private.hw56_effective_department_lines i where i.order_id=p_order and i.department=p_department and i.effective_quantity>0) THEN RAISE EXCEPTION 'No active items in department' USING errcode='22023';END IF;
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
END $function$
;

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
 'id',o.id,'order_number',o.order_number,'table_number',o.table_number,'order_type',o.order_type,
 'status',d.status,'revision',d.revision,'created_at',o.created_at,'notes',o.notes,
 'items',(SELECT jsonb_agg(jsonb_build_object('product_name',i.product_name,'quantity',i.effective_quantity,'selected_options',i.selected_options,'notes',i.notes,
 'item_id',i.id,'original_quantity',i.quantity,'voided_quantity',i.voided_quantity,
 'void_history',coalesce((select dl.void_history from private.hw56_effective_department_lines dl where dl.order_item_id=i.id and dl.department=p_department),'[]'::jsonb)) ORDER BY i.created_at,i.id)
 FROM private.hw53_item_departments x JOIN private.hw56_effective_items i ON i.id=x.order_item_id
 WHERE x.order_id=o.id AND x.department=p_department)
 ) ORDER BY o.created_at DESC,o.id),'[]'::jsonb) INTO result
 FROM private.hw53_department_progress d JOIN public.orders o ON o.id=d.order_id
 JOIN public.sala_session_orders so ON so.order_id=o.id JOIN public.sala_table_sessions s ON s.id=so.session_id
 WHERE d.department=p_department AND d.status<>'voided' AND o.order_type='dine_in' AND o.status IN ('received','accepted','preparing','ready') AND s.closed_at IS NULL;
 RETURN result;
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
if exists(select 1 from private.hw56_void_notices n where n.session_id=p_session and n.acknowledged_at is null) then raise exception 'Pending void notices: acknowledge first' using errcode='22023';end if;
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

CREATE OR REPLACE FUNCTION private.sala_payment_summary(p_session uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare b jsonb; paid bigint; total bigint; persons jsonb; general_paid bigint;
begin
b:=private.sala_bill(p_session);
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
return b||jsonb_build_object('paid_cents',paid,'remaining_cents',greatest(total-paid,0),'overpaid_cents',greatest(paid-total,0),'pending_void_notices',(select count(*) from private.hw56_void_notices n where n.session_id=p_session and n.acknowledged_at is null),'payment_enabled', not exists(select 1 from private.hw56_void_notices n where n.session_id=p_session and n.acknowledged_at is null) and (b->>'closed_at') is null and not (b->>'reconciliation_required')::boolean and total>paid and public.staff_has_operation_access('cash','view_orders') and public.staff_has_operation_access('cash','register_payment'));
end $function$
;

CREATE OR REPLACE FUNCTION private.hw56_ack_void_notice(p_request uuid, p_department text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare n private.hw56_void_notices; a private.hw56_void_acknowledgements; d private.hw53_department_progress; o public.orders; combined text; changed integer;
begin
 if not private.hw53_department_allowed(p_department,'view_orders')
 or not private.hw53_department_allowed(p_department,'update_order_status') then
 raise exception 'Department operation not authorized' using errcode='42501';end if;
 select * into n from private.hw56_void_notices where request_id=p_request and department=p_department;
 if not found then raise exception 'Notice unavailable' using errcode='22023';end if;
 perform 1 from public.sala_table_sessions where id=n.session_id for update;
 if not found then raise exception 'Session unavailable' using errcode='22023';end if;
 select * into o from public.orders where id=n.order_id for update;
 select * into d from private.hw53_department_progress where order_id=n.order_id and department=p_department for update;
 if o.id is null or d.order_id is null then raise exception 'Order routing unavailable' using errcode='22023';end if;
 insert into private.hw56_void_acknowledgements(request_id,actor_id) values(p_request,auth.uid())
 on conflict(request_id) do nothing;
 get diagnostics changed=row_count;
 if changed=1 and d.status<>'voided' and not exists(select 1 from private.hw56_void_notices v where v.order_id=n.order_id and v.department=p_department and v.acknowledged_at is null)
 and exists(select 1 from private.hw56_effective_department_lines i where i.order_id=n.order_id and i.department=p_department)
 and not exists(select 1 from private.hw56_effective_department_lines i where i.order_id=n.order_id and i.department=p_department and i.effective_quantity<>0) then
  perform private.hw53_assert_unfrozen(n.session_id);
  perform private.hw53_assert_no_roman_plan(n.session_id);
  update private.hw53_department_progress set status='voided',revision=revision+1,actor_id=auth.uid(),updated_at=now() where order_id=n.order_id and department=p_department;
  select private.hw53_aggregate_department_state(array_agg(status)) into combined from private.hw53_department_progress where order_id=n.order_id;
  if combined is null then raise exception 'Invalid department state' using errcode='22023';end if;
  if combined='cancelled' and exists(select 1 from private.hw56_effective_items i where i.order_id=n.order_id and i.effective_quantity<>0) then raise exception 'Cannot cancel order with active items' using errcode='22023';end if;
  update public.orders set status=combined,updated_at=now() where id=n.order_id;
  update public.sala_table_sessions set revision=revision+1,updated_at=now() where id=n.session_id;
  insert into public.order_events(order_id,actor_id,event_type,details) values(n.order_id,auth.uid(),'status_changed',jsonb_build_object('department',p_department,'department_status','voided','from',o.status,'to',combined,'reason','all_department_items_voided'));
 end if;
 select * into a from private.hw56_void_acknowledgements where request_id=p_request;
 return jsonb_build_object('request_id',a.request_id,'acknowledged_by',a.actor_id,'acknowledged_at',a.acknowledged_at);
end $function$
;

revoke all on function private.hw56_ack_void_notice(uuid,text) from public,anon,authenticated,service_role;
-- The normal payment reservation and Roman plan paths already consult payment_enabled.
-- Full cancellation changes only order status after acknowledgements; original items and ledger persist.
