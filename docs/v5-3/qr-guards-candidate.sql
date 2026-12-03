CREATE TABLE private.hw53_qr_registry (
 table_number text PRIMARY KEY CHECK(table_number ~ '^[1-9][0-9]{0,3}$'),
 qr_key uuid NOT NULL UNIQUE DEFAULT gen_random_uuid(),
 created_by uuid NOT NULL REFERENCES public.profiles(id),
 created_at timestamptz NOT NULL DEFAULT now()
);
-- HW53 STATEMENT --
ALTER TABLE private.hw53_qr_registry ENABLE ROW LEVEL SECURITY;
-- HW53 STATEMENT --
REVOKE ALL ON private.hw53_qr_registry FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_provision_qr(p_table_number text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE k uuid;
BEGIN
 if auth.uid() is null or not public.is_homelywood_admin() then raise exception 'Admin required' using errcode='42501';end if;
 if p_table_number is null or p_table_number !~ '^[1-9][0-9]{0,3}$' then raise exception 'Invalid table number' using errcode='22023';end if;
 insert into private.hw53_qr_registry(table_number,created_by) values(p_table_number,auth.uid()) on conflict(table_number) do nothing;
 select qr_key into k from private.hw53_qr_registry where table_number=p_table_number;
 return k;
END $fn$;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_open_access_trigger() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
BEGIN
 if new.closed_at is null then
  insert into private.hw53_table_access(session_id,issued_by) values(new.id,new.responsible_id) on conflict(session_id) do nothing;
 end if;
 return new;
END $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_open_access_trigger() FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
CREATE TRIGGER hw53_open_access AFTER INSERT ON public.sala_table_sessions FOR EACH ROW EXECUTE FUNCTION private.hw53_open_access_trigger();
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_join_table(p_qr uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE s public.sala_table_sessions; t uuid; n text;
BEGIN
 select table_number into n from private.hw53_qr_registry where qr_key=p_qr;
 if not found then raise exception 'Table unavailable' using errcode='22023';end if;
 select * into s from public.sala_table_sessions where table_number=n and closed_at is null for update;
 if not found then raise exception 'Table unavailable' using errcode='22023';end if;
 if exists(select 1 from public.sala_payments where session_id=s.id) then raise exception 'Payment already registered: contact Sala' using errcode='22023';end if;
 select token into t from private.hw53_table_access where session_id=s.id;
 if t is null then raise exception 'Table unavailable' using errcode='22023';end if;
 return jsonb_build_object('table_number',s.table_number,'session_id',s.id,'access',t);
END $fn$;
-- HW53 STATEMENT --
CREATE FUNCTION public.hw53_provision_qr(p_table_number text) RETURNS uuid LANGUAGE sql SET search_path TO '' AS $fn$ select private.hw53_provision_qr(p_table_number) $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_provision_qr(text) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION private.hw53_provision_qr(text) TO authenticated;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION public.hw53_provision_qr(text) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION public.hw53_provision_qr(text) TO authenticated;
-- HW53 STATEMENT --
CREATE FUNCTION public.hw53_join_table(p_qr uuid) RETURNS jsonb LANGUAGE sql SET search_path TO '' AS $fn$ select private.hw53_join_table(p_qr) $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_join_table(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION private.hw53_join_table(uuid) TO authenticated,anon;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION public.hw53_join_table(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION public.hw53_join_table(uuid) TO authenticated,anon;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION public.create_customer_order_atomic(p_order_code text, p_order_type text, p_requested_time text, p_customer_name text, p_phone text, p_delivery_address text, p_notes text, p_payment_method text, p_total numeric, p_idempotency_key text, p_items jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 raise exception 'Legacy ordering disabled in MANGIA QUI' using errcode='22023';
end;
$function$;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION public.create_staff_table_order_atomic(p_table_number text, p_items jsonb, p_notes text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 raise exception 'Legacy ordering disabled in MANGIA QUI' using errcode='22023';
end;
$function$;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION private.insert_customer_order_atomic(p_order jsonb, p_items jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 raise exception 'Legacy ordering disabled in MANGIA QUI' using errcode='22023';
end;
$function$;
-- HW53 STATEMENT --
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
end $function$;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION private.sala_register_payment_core(p_session uuid, p_request uuid, p_amount bigint, p_method text, p_expected_total bigint, p_expected_paid bigint, p_person integer, p_roman_plan uuid)
 RETURNS sala_payments
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s public.sala_table_sessions; r public.sala_payments; b jsonb;
begin
if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') or not public.staff_has_operation_access('cash','register_payment') then raise exception 'Permission denied' using errcode='42501';end if;
if p_request is null or p_amount is null or p_amount<=0 or p_method is null or p_method not in ('cash','pos') then raise exception 'Invalid payment';end if;
select * into s from public.sala_table_sessions where id=p_session for update;
if s.id is null then raise exception 'Session unavailable';end if;
select * into r from public.sala_payments where request_id=p_request;
if r.id is not null then
if r.session_id is distinct from p_session or r.amount_cents is distinct from p_amount or r.method is distinct from p_method or r.actor_id is distinct from auth.uid() or r.person_number is distinct from p_person then raise exception 'Request identifier already used';end if;
return r;
end if;
if exists(select 1 from public.sala_roman_plans rp where rp.session_id=p_session and rp.cancelled_at is null and rp.id is distinct from p_roman_plan) then raise exception 'Active Roman plan: pay its shares';end if;
if s.closed_at is not null then raise exception 'Session closed';end if;
if exists(select 1 from private.hw53_dine_requests where session_id=p_session and status='pending') then raise exception 'Pending customer requests: resolve in Sala' using errcode='22023';end if;
b:=private.sala_payment_summary(p_session);
if (b->>'reconciliation_required')::boolean or (b->>'overpaid_cents')::bigint>0 then raise exception 'Reconciliation required';end if;
if (b->>'total_cents')::bigint is distinct from p_expected_total or (b->>'paid_cents')::bigint is distinct from p_expected_paid then raise exception 'Bill changed' using errcode='40001';end if;
if not coalesce((b->>'payment_enabled')::boolean,false) then raise exception 'Payment disabled';end if;
if p_amount>(b->>'remaining_cents')::bigint then raise exception 'Amount exceeds balance';end if;
if p_person is not null then
if p_person<1 or p_person>s.covers then raise exception 'Invalid person';end if;
if not exists(select 1 from jsonb_array_elements(b->'people') x where (x->>'person')::integer=p_person and (x->>'remaining_cents')::bigint>=p_amount) then raise exception 'Amount exceeds person balance';end if;
end if;
insert into public.sala_payments(request_id,session_id,amount_cents,method,actor_id,person_number) values(p_request,p_session,p_amount,p_method,auth.uid(),p_person) returning * into r;
return r;
end $function$;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION public.staff_update_customer_order_status(p_order_id uuid, p_status text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 raise exception 'Legacy ordering disabled in MANGIA QUI' using errcode='22023';
end;
$function$;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION public.submit_customer_order(p_order jsonb, p_items jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
 raise exception 'Legacy ordering disabled in MANGIA QUI' using errcode='22023';
end;
$function$;
