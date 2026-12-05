CREATE FUNCTION private.sala_finalize_table(p_session uuid, p_revision bigint)
 RETURNS public.sala_table_sessions
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare s public.sala_table_sessions; b jsonb;
begin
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

REVOKE ALL ON FUNCTION private.sala_finalize_table(uuid,bigint) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.sala_close_table(p_session uuid, p_revision bigint)
RETURNS public.sala_table_sessions
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') or not public.staff_has_operation_access('cash','close_cash') then raise exception 'Permission denied' using errcode='42501';end if;
  RETURN private.sala_finalize_table(p_session, p_revision);
END;
$$;

CREATE FUNCTION private.sala_can_close_from_floor(p_responsible uuid)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT (SELECT auth.uid()) IS NOT NULL
    AND public.staff_has_operation_access('waiter', 'view_tables')
    AND (
      (public.staff_has_operation_access('waiter', 'edit_order')
        AND (coalesce(p_responsible = (SELECT auth.uid()), false) OR public.is_homelywood_manager()))
      OR (public.staff_has_operation_access('cash', 'view_orders')
        AND public.staff_has_operation_access('cash', 'close_cash'))
    );
$$;

CREATE FUNCTION private.sala_staff_close_options(p_session uuid)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  s public.sala_table_sessions;
  b jsonb;
  mode text;
BEGIN
  IF NOT public.staff_has_operation_access('waiter', 'view_tables') THEN
    RAISE EXCEPTION 'Permission denied' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO s FROM public.sala_table_sessions WHERE id = p_session AND session_kind = 'table';
  IF s.id IS NULL THEN RAISE EXCEPTION 'Session unavailable' USING ERRCODE = '22023'; END IF;
  IF NOT private.sala_can_close_from_floor(s.responsible_id) THEN
    RAISE EXCEPTION 'Permission denied' USING ERRCODE = '42501';
  END IF;
  IF s.closed_at IS NOT NULL THEN RETURN jsonb_build_object('mode', 'closed'); END IF;

  b := private.sala_payment_summary(s.id);
  IF (b->>'reconciliation_required')::boolean OR (b->>'overpaid_cents')::bigint <> 0 THEN
    mode := 'review';
  ELSIF (b->>'remaining_cents')::bigint = 0 THEN
    mode := 'ready';
  ELSIF (b->>'consumption_cents')::bigint = 0
    AND (b->>'remaining_cents')::bigint = (b->>'cover_cents')::bigint
    AND (b->>'paid_cents')::bigint = 0
    AND (
      public.staff_has_operation_access('waiter', 'edit_order')
      OR (public.staff_has_operation_access('cash', 'view_orders')
        AND public.staff_has_operation_access('cash', 'register_payment'))
    )
    AND NOT EXISTS (SELECT 1 FROM public.sala_session_orders WHERE session_id = s.id)
    AND NOT EXISTS (SELECT 1 FROM public.sala_payments WHERE session_id = s.id) THEN
    mode := 'empty';
  ELSE
    mode := 'balance';
  END IF;
  RETURN jsonb_build_object(
    'mode', mode, 'session_id', s.id, 'revision', s.revision,
    'cover_revision', (b->>'cover_revision')::bigint,
    'remaining_cents', (b->>'remaining_cents')::bigint
  );
END;
$$;

CREATE FUNCTION private.sala_staff_close_table(
  p_session uuid, p_revision bigint, p_cover_revision bigint, p_remove_covers boolean
)
RETURNS public.sala_table_sessions
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE s public.sala_table_sessions;
BEGIN
  IF NOT public.staff_has_operation_access('waiter', 'view_tables') THEN
    RAISE EXCEPTION 'Permission denied' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO s FROM public.sala_table_sessions
  WHERE id = p_session AND session_kind = 'table' FOR UPDATE;
  IF s.id IS NULL THEN RAISE EXCEPTION 'Session unavailable' USING ERRCODE = '22023'; END IF;
  IF NOT private.sala_can_close_from_floor(s.responsible_id) THEN
    RAISE EXCEPTION 'Permission denied' USING ERRCODE = '42501';
  END IF;
  IF s.closed_at IS NOT NULL THEN RETURN s; END IF;
  IF s.revision IS DISTINCT FROM p_revision THEN
    RAISE EXCEPTION 'Session changed' USING ERRCODE = '40001';
  END IF;

  IF p_remove_covers IS TRUE THEN
    IF (private.sala_staff_close_options(s.id)->>'mode') IS DISTINCT FROM 'empty' THEN
      RAISE EXCEPTION 'Table is not empty' USING ERRCODE = '22023';
    END IF;
    PERFORM private.sala_set_covers(s.id, p_cover_revision, '{}'::integer[]);
  END IF;

  RETURN private.sala_finalize_table(s.id, p_revision);
END;
$$;

CREATE FUNCTION public.sala_staff_close_options(p_session uuid)
RETURNS jsonb
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = ''
AS $$ SELECT private.sala_staff_close_options(p_session); $$;

CREATE FUNCTION public.sala_staff_close_table(
  p_session uuid, p_revision bigint, p_cover_revision bigint, p_remove_covers boolean
)
RETURNS public.sala_table_sessions
LANGUAGE sql SECURITY INVOKER
SET search_path = ''
AS $$ SELECT private.sala_staff_close_table(p_session, p_revision, p_cover_revision, p_remove_covers); $$;

REVOKE ALL ON FUNCTION private.sala_can_close_from_floor(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.sala_staff_close_options(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.sala_staff_close_table(uuid,bigint,bigint,boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.sala_staff_close_options(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.sala_staff_close_table(uuid,bigint,bigint,boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.sala_staff_close_options(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION private.sala_staff_close_table(uuid,bigint,bigint,boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.sala_staff_close_options(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.sala_staff_close_table(uuid,bigint,bigint,boolean) TO authenticated;
