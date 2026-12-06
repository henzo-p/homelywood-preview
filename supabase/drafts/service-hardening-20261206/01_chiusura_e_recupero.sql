CREATE FUNCTION private.hw_has_unserved_ready(p_session uuid)
RETURNS boolean LANGUAGE sql STABLE SET search_path TO '' AS $fn$
 SELECT EXISTS(
  SELECT 1 FROM public.sala_session_orders so
  JOIN public.orders o ON o.id=so.order_id
  JOIN private.hw53_department_progress d ON d.order_id=o.id
  WHERE so.session_id=p_session AND o.order_type='dine_in' AND o.status='ready' AND d.status='ready'
  AND EXISTS(SELECT 1 FROM private.hw56_effective_department_lines i
             WHERE i.order_id=o.id AND i.department=d.department AND i.effective_quantity>0)
  AND NOT EXISTS(SELECT 1 FROM private.hw_sala_served_departments x WHERE x.order_id=o.id AND x.department=d.department)
 )
$fn$;
REVOKE ALL ON FUNCTION private.hw_has_unserved_ready(uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.sala_finalize_table(p_session uuid, p_revision bigint)
 RETURNS sala_table_sessions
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
if private.hw_has_unserved_ready(p_session) then
  raise exception 'Orders ready to serve: confirm in Sala' using errcode='22023';
end if;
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
CREATE OR REPLACE FUNCTION private.sala_staff_close_options(p_session uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
    mode := CASE WHEN private.hw_has_unserved_ready(p_session) THEN 'unserved' ELSE 'ready' END;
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
$function$
;
CREATE OR REPLACE FUNCTION private.hw53_checkout_status(p_session uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE r private.hw53_checkout_reservations;
BEGIN
 if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') then raise exception 'Permission denied' using errcode='42501';end if;
 select * into r from private.hw53_checkout_reservations where session_id=p_session and state='reserved';
 if not found then return jsonb_build_object('reserved',false);end if;
 return jsonb_build_object('reserved',true,'mine',r.actor_id=auth.uid(),'request_id',case when r.actor_id=auth.uid() or public.is_homelywood_admin() then r.request_id else null end,'amount_cents',r.amount_cents,'method',r.method,'person_number',r.person_number,'expected_total',r.expected_total,'expected_paid',r.expected_paid,'roman_plan',r.roman_plan,'roman_person',r.roman_person,'created_at',r.created_at,
 'can_recover', r.actor_id<>auth.uid() AND coalesce(public.is_homelywood_admin(),false)
  AND coalesce(public.staff_has_operation_access('cash','register_payment'),false));
END $function$
;
CREATE TABLE private.hw_checkout_recovery_audit (
 request_id uuid PRIMARY KEY,
 session_id uuid NOT NULL,
 original_actor uuid NOT NULL,
 reviewed_by uuid NOT NULL,
 amount_cents bigint NOT NULL CHECK (amount_cents > 0),
 method text NOT NULL CHECK (method IN ('cash','pos')),
 receipt_reference text NOT NULL,
 payment_id uuid NOT NULL UNIQUE,
 recorded_at timestamptz NOT NULL DEFAULT now(),
 CONSTRAINT hw_checkout_recovery_reference UNIQUE(method,receipt_reference)
);
ALTER TABLE private.hw_checkout_recovery_audit ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.hw_checkout_recovery_audit FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.hw_cash_recover_received(p_session uuid,p_request uuid,p_amount bigint,p_method text,p_reference text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE
 who uuid := auth.uid();
 receipt text := upper(btrim(p_reference));
 s public.sala_table_sessions;
 r private.hw53_checkout_reservations;
 logged private.hw_checkout_recovery_audit;
 payment public.sala_payments;
BEGIN
 IF who IS NULL OR NOT coalesce(public.is_homelywood_admin(),false)
    OR NOT coalesce(public.staff_has_operation_access('cash','view_orders'),false)
    OR NOT coalesce(public.staff_has_operation_access('cash','register_payment'),false)
 THEN RAISE EXCEPTION 'Permission denied' USING ERRCODE='42501'; END IF;
 IF p_session IS NULL OR p_request IS NULL OR p_amount IS NULL OR p_amount <= 0
    OR p_method IS NULL OR p_method NOT IN ('cash','pos')
    OR receipt IS NULL OR receipt !~ '^[A-Z0-9][A-Z0-9 /_.:-]{4,79}$'
 THEN RAISE EXCEPTION 'Valid receipt reference required' USING ERRCODE='22023'; END IF;
 SELECT * INTO s FROM public.sala_table_sessions WHERE id=p_session FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Session unavailable' USING ERRCODE='22023'; END IF;
 SELECT * INTO logged FROM private.hw_checkout_recovery_audit WHERE request_id=p_request;
 IF FOUND THEN
   IF logged.session_id IS DISTINCT FROM p_session OR logged.amount_cents IS DISTINCT FROM p_amount
      OR logged.method IS DISTINCT FROM p_method OR logged.receipt_reference IS DISTINCT FROM receipt
   THEN RAISE EXCEPTION 'Recovery already recorded with different details' USING ERRCODE='22023'; END IF;
   RETURN jsonb_build_object('state','recorded','request_id',p_request,'payment_id',logged.payment_id);
 END IF;
 IF s.closed_at IS NOT NULL THEN RAISE EXCEPTION 'Session closed' USING ERRCODE='22023'; END IF;
 SELECT * INTO r FROM private.hw53_checkout_reservations WHERE request_id=p_request AND session_id=p_session FOR UPDATE;
 IF NOT FOUND OR r.state <> 'reserved' OR r.actor_id=who OR r.amount_cents IS DISTINCT FROM p_amount
    OR r.method IS DISTINCT FROM p_method
 THEN RAISE EXCEPTION 'Reservation changed or already handled' USING ERRCODE='40001'; END IF;
 -- Transfer attribution and finalize in the same transaction. Any failure rolls both back.
 UPDATE private.hw53_checkout_reservations SET actor_id=who WHERE request_id=p_request;
 IF r.roman_plan IS NOT NULL THEN
   payment := private.sala_pay_roman_share(r.roman_plan,r.roman_person,r.request_id,r.method);
 ELSE
   payment := private.sala_register_payment_core(r.session_id,r.request_id,r.amount_cents,r.method,
     r.expected_total,r.expected_paid,r.person_number,NULL);
 END IF;
 IF payment.id IS NULL OR payment.session_id IS DISTINCT FROM p_session OR payment.amount_cents IS DISTINCT FROM r.amount_cents
 THEN RAISE EXCEPTION 'Recovery not confirmed' USING ERRCODE='22023'; END IF;
 INSERT INTO private.hw_checkout_recovery_audit(request_id,session_id,original_actor,reviewed_by,amount_cents,method,receipt_reference,payment_id)
 VALUES(p_request,p_session,r.actor_id,who,r.amount_cents,r.method,receipt,payment.id);
 RETURN jsonb_build_object('state','recorded','request_id',p_request,'payment_id',payment.id);
END
$fn$;
REVOKE ALL ON FUNCTION public.hw_cash_recover_received(uuid,uuid,bigint,text,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.hw_cash_recover_received(uuid,uuid,bigint,text,text) TO authenticated;
