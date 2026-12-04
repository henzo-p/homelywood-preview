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
 -- Bar can confirm readiness directly. Keep the existing transitions for older clients.
 IF NOT (
   (p_department='bar' AND d.status IN ('received','accepted','preparing') AND p_status='ready')
   OR (d.status='received' AND p_status='accepted')
   OR (d.status='accepted' AND p_status='preparing')
   OR (d.status='preparing' AND p_status='ready')
 ) THEN RAISE EXCEPTION 'Invalid department transition' USING errcode='22023'; END IF;
 UPDATE private.hw53_department_progress SET status=p_status,revision=revision+1,actor_id=auth.uid(),updated_at=now()
 WHERE order_id=p_order AND department=p_department RETURNING * INTO d;
 SELECT private.hw53_aggregate_department_state(array_agg(status)) INTO combined FROM private.hw53_department_progress WHERE order_id=p_order;
 IF combined IS NULL THEN RAISE EXCEPTION 'Department state invalid' USING errcode='22023'; END IF;
 UPDATE public.orders SET status=combined,updated_at=now() WHERE id=p_order;
 INSERT INTO public.order_events(order_id,actor_id,event_type,details)
 VALUES(p_order,auth.uid(),'status_changed',jsonb_build_object('department',p_department,'department_status',p_status,'from',o.status,'to',combined,'department_revision',d.revision));
 RETURN jsonb_build_object('status',d.status,'revision',d.revision,'order_status',combined);
END $function$;
