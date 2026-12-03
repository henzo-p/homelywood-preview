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
