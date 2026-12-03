CREATE TABLE private.hw53_checkout_reservations (
 request_id uuid PRIMARY KEY,
 session_id uuid NOT NULL REFERENCES public.sala_table_sessions(id),
 actor_id uuid NOT NULL REFERENCES public.profiles(id),
 amount_cents bigint NOT NULL CHECK(amount_cents>0),
 method text NOT NULL CHECK(method IN ('cash','pos')),
 person_number integer,
 expected_total bigint NOT NULL,
 expected_paid bigint NOT NULL,
 state text NOT NULL DEFAULT 'reserved' CHECK(state IN ('reserved','recorded','cancelled')),
 created_at timestamptz NOT NULL DEFAULT now(),
 resolved_at timestamptz,
 resolved_by uuid REFERENCES public.profiles(id),
 resolution_note text
);
-- HW53 STATEMENT --
CREATE UNIQUE INDEX hw53_checkout_one_active ON private.hw53_checkout_reservations(session_id) WHERE state='reserved';
-- HW53 STATEMENT --
ALTER TABLE private.hw53_checkout_reservations ENABLE ROW LEVEL SECURITY;
-- HW53 STATEMENT --
REVOKE ALL ON private.hw53_checkout_reservations FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_assert_unfrozen(p_session uuid) RETURNS void
LANGUAGE plpgsql SET search_path TO '' AS $fn$
BEGIN
 IF EXISTS(select 1 from private.hw53_checkout_reservations where session_id=p_session and state='reserved') THEN raise exception 'Checkout reserved: contact cash desk' using errcode='22023';END IF;
END $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_assert_unfrozen(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_reserve_payment(p_session uuid,p_request uuid,p_amount bigint,p_method text,p_expected_total bigint,p_expected_paid bigint,p_person integer) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE s public.sala_table_sessions; r private.hw53_checkout_reservations; b jsonb;
BEGIN
 if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') or not public.staff_has_operation_access('cash','register_payment') then raise exception 'Permission denied' using errcode='42501';end if;
 if p_request is null or p_amount is null or p_amount<=0 or p_method not in ('cash','pos') or p_method is null or p_expected_total is null or p_expected_paid is null then raise exception 'Invalid payment' using errcode='22023';end if;
 select * into s from public.sala_table_sessions where id=p_session for update;
 if not found then raise exception 'Session unavailable' using errcode='22023';end if;
 select * into r from private.hw53_checkout_reservations where request_id=p_request;
 if found then
  if r.session_id is distinct from p_session or r.actor_id is distinct from auth.uid() or r.amount_cents is distinct from p_amount or r.method is distinct from p_method or r.person_number is distinct from p_person or r.expected_total is distinct from p_expected_total or r.expected_paid is distinct from p_expected_paid then raise exception 'Request identifier already used' using errcode='22023';end if;
  return jsonb_build_object('request_id',r.request_id,'state',r.state,'amount_cents',r.amount_cents);
 end if;
 if s.closed_at is not null then raise exception 'Session closed' using errcode='22023';end if;
 perform private.hw53_assert_unfrozen(p_session);
 if exists(select 1 from private.hw53_dine_requests where session_id=p_session and status='pending') then raise exception 'Pending customer requests: resolve in Sala' using errcode='22023';end if;
 if exists(select 1 from public.sala_roman_plans where session_id=p_session and cancelled_at is null) then raise exception 'Active Roman plan: manual review required' using errcode='22023';end if;
 b:=private.sala_payment_summary(p_session);
 if (b->>'reconciliation_required')::boolean or not coalesce((b->>'payment_enabled')::boolean,false) then raise exception 'Payment disabled' using errcode='22023';end if;
 if (b->>'total_cents')::bigint is distinct from p_expected_total or (b->>'paid_cents')::bigint is distinct from p_expected_paid then raise exception 'Bill changed' using errcode='40001';end if;
 if p_amount>(b->>'remaining_cents')::bigint then raise exception 'Amount exceeds balance' using errcode='22023';end if;
 if p_person is not null and (p_person<1 or p_person>s.covers or not exists(select 1 from jsonb_array_elements(b->'people') x where (x->>'person')::integer=p_person and (x->>'remaining_cents')::bigint>=p_amount)) then raise exception 'Amount exceeds person balance' using errcode='22023';end if;
 insert into private.hw53_checkout_reservations(request_id,session_id,actor_id,amount_cents,method,person_number,expected_total,expected_paid) values(p_request,p_session,auth.uid(),p_amount,p_method,p_person,p_expected_total,p_expected_paid) returning * into r;
 return jsonb_build_object('request_id',r.request_id,'state',r.state,'amount_cents',r.amount_cents);
END $fn$;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_checkout_status(p_session uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE r private.hw53_checkout_reservations;
BEGIN
 if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') then raise exception 'Permission denied' using errcode='42501';end if;
 select * into r from private.hw53_checkout_reservations where session_id=p_session and state='reserved';
 if not found then return jsonb_build_object('reserved',false);end if;
 return jsonb_build_object('reserved',true,'mine',r.actor_id=auth.uid(),'request_id',case when r.actor_id=auth.uid() or public.is_homelywood_admin() then r.request_id else null end,'amount_cents',r.amount_cents,'method',r.method,'person_number',r.person_number,'expected_total',r.expected_total,'expected_paid',r.expected_paid,'created_at',r.created_at);
END $fn$;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_cancel_reservation(p_session uuid,p_request uuid,p_reason text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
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
 return jsonb_build_object('state','cancelled','request_id',r.request_id);
END $fn$;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_session_freeze_trigger() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
BEGIN
 if new.covers is distinct from old.covers or new.closed_at is distinct from old.closed_at then perform private.hw53_assert_unfrozen(old.id);end if;
 return new;
END $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_session_freeze_trigger() FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
CREATE TRIGGER hw53_session_freeze BEFORE UPDATE ON public.sala_table_sessions FOR EACH ROW EXECUTE FUNCTION private.hw53_session_freeze_trigger();
-- HW53 STATEMENT --
CREATE FUNCTION public.hw53_reserve_payment(p_session uuid,p_request uuid,p_amount bigint,p_method text,p_expected_total bigint,p_expected_paid bigint,p_person integer) RETURNS jsonb LANGUAGE sql SET search_path TO '' AS $fn$ select private.hw53_reserve_payment(p_session,p_request,p_amount,p_method,p_expected_total,p_expected_paid,p_person) $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_reserve_payment(uuid,uuid,bigint,text,bigint,bigint,integer) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION private.hw53_reserve_payment(uuid,uuid,bigint,text,bigint,bigint,integer) TO authenticated;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION public.hw53_reserve_payment(uuid,uuid,bigint,text,bigint,bigint,integer) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION public.hw53_reserve_payment(uuid,uuid,bigint,text,bigint,bigint,integer) TO authenticated;
-- HW53 STATEMENT --
CREATE FUNCTION public.hw53_checkout_status(p_session uuid) RETURNS jsonb LANGUAGE sql SET search_path TO '' AS $fn$ select private.hw53_checkout_status(p_session) $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_checkout_status(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION private.hw53_checkout_status(uuid) TO authenticated;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION public.hw53_checkout_status(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION public.hw53_checkout_status(uuid) TO authenticated;
-- HW53 STATEMENT --
CREATE FUNCTION public.hw53_cancel_reservation(p_session uuid,p_request uuid,p_reason text) RETURNS jsonb LANGUAGE sql SET search_path TO '' AS $fn$ select private.hw53_cancel_reservation(p_session,p_request,p_reason) $fn$;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION private.hw53_cancel_reservation(uuid,uuid,text) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION private.hw53_cancel_reservation(uuid,uuid,text) TO authenticated;
-- HW53 STATEMENT --
REVOKE ALL ON FUNCTION public.hw53_cancel_reservation(uuid,uuid,text) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
GRANT EXECUTE ON FUNCTION public.hw53_cancel_reservation(uuid,uuid,text) TO authenticated;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION private.sala_cancel_roman_plan(p_plan uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s public.sala_table_sessions; plan public.sala_roman_plans;
begin
if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') or not public.staff_has_operation_access('cash','register_payment') then raise exception 'Permission denied' using errcode='42501';end if;
select * into plan from public.sala_roman_plans where id=p_plan;
select * into s from public.sala_table_sessions where id=plan.session_id and closed_at is null for update;
if s.id is null then raise exception 'Session unavailable';end if;
perform private.hw53_assert_unfrozen(s.id);
if exists(select 1 from public.sala_roman_shares where plan_id=p_plan and payment_id is not null) then raise exception 'Paid shares: accounting adjustment required';end if;
update public.sala_roman_plans set cancelled_at=now(),cancelled_by=auth.uid() where id=p_plan and cancelled_at is null;
end $function$;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION private.sala_create_roman_plan(p_session uuid, p_people integer[], p_expected_total bigint, p_expected_paid bigint)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s public.sala_table_sessions; b jsonb; people integer[]; n integer; amount bigint; pid uuid;
begin
 if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') or not public.staff_has_operation_access('cash','register_payment') then raise exception 'Permission denied' using errcode='42501';end if;
 select * into s from public.sala_table_sessions where id=p_session and closed_at is null for update;
 if s.id is null then raise exception 'Session unavailable';end if;
perform private.hw53_assert_unfrozen(s.id);
 b:=private.sala_payment_summary(p_session);
 if not coalesce((b->>'payment_enabled')::boolean,false) then raise exception 'Payment disabled';end if;
 if (b->>'total_cents')::bigint is distinct from p_expected_total or (b->>'paid_cents')::bigint is distinct from p_expected_paid then raise exception 'Bill changed' using errcode='40001';end if;
 select array_agg(distinct x order by x) into people from unnest(p_people) x;
 n:=coalesce(cardinality(people),0);amount:=(b->>'remaining_cents')::bigint;
 if n<2 or n>60 or amount<n or exists(select 1 from unnest(people) x where x is null or x<1 or x>s.covers) then raise exception 'Invalid participants';end if;
 insert into public.sala_roman_plans(session_id,total_cents,paid_before_cents,created_by) values(p_session,amount,p_expected_paid,auth.uid()) returning id into pid;
 insert into public.sala_roman_shares(plan_id,person_number,amount_cents) select pid,x,amount/n+case when ord<=mod(amount,n) then 1 else 0 end from unnest(people) with ordinality t(x,ord);
 return pid;
end $function$;
-- HW53 STATEMENT --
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
if exists(select 1 from public.sala_payments where session_id=sid) then raise exception 'Payment recorded: accounting adjustment required';end if;
if TG_OP='DELETE' then return old;else return new;end if;
end $function$;
-- HW53 STATEMENT --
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
 if not ((v_current='received' and p_status in ('accepted','preparing','cancelled')) or (v_current='accepted' and p_status in ('preparing','cancelled')) or (v_current='preparing' and p_status in ('ready','cancelled')) or (v_current='ready' and p_status='completed')) then raise exception 'Invalid status transition: % -> %',v_current,p_status using errcode='22023'; end if;
 update public.orders set status=p_status,updated_at=now() where id=p_order_id;
 insert into public.order_events(order_id,actor_id,event_type,details) values(p_order_id,v_user,'status_changed',jsonb_build_object('from',v_current,'to',p_status));
end; $function$;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION private.hw53_submit(p_access uuid,p_device uuid,p_request uuid,p_order jsonb,p_items jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE s public.sala_table_sessions; r private.hw53_dine_requests; q jsonb; sid uuid; n text;
BEGIN
 if p_access is null or p_device is null or p_request is null or p_device=p_access or p_device=p_request or p_access=p_request then raise exception 'Invalid request credentials' using errcode='22023';end if;
 if jsonb_typeof(p_order) is distinct from 'object' or p_order->>'order_type' is distinct from 'dine_in' then raise exception 'service_not_enabled' using errcode='22023';end if;
 n:=nullif(btrim(p_order->>'notes'),'');
 if length(n)>1000 or octet_length(p_items::text)>100000 then raise exception 'Request too large' using errcode='22023';end if;
 select session_id into sid from private.hw53_table_access where token=p_access;
 select * into s from public.sala_table_sessions where id=sid for update;
 if not found then raise exception 'Session unavailable' using errcode='22023';end if;
 select * into r from private.hw53_dine_requests where id=p_request;
 if found then
  if r.session_id is distinct from s.id or r.device_token is distinct from p_device or r.customer_id is distinct from auth.uid() or r.raw_items is distinct from p_items or r.notes is distinct from n or (r.quote->>'total')::numeric is distinct from (p_order->>'total')::numeric then raise exception 'Request identifier already used' using errcode='22023';end if;
  return jsonb_build_object('id',r.id,'status',r.status,'table_number',s.table_number,'total',r.quote->'total');
 end if;
 if s.closed_at is not null then raise exception 'Session closed' using errcode='22023';end if;
 perform private.hw53_assert_unfrozen(s.id);
 if exists(select 1 from public.sala_payments where session_id=s.id) then raise exception 'Payment already registered: contact Sala' using errcode='22023';end if;
 if (select count(*) from private.hw53_dine_requests where session_id=s.id and status='pending')>=20 then raise exception 'Too many pending requests' using errcode='22023';end if;
 q:=private.hw53_quote_dine_in(p_order,p_items);
 insert into private.hw53_dine_requests(id,session_id,device_token,customer_id,raw_items,quote,notes) values(p_request,s.id,p_device,auth.uid(),p_items,q,n);
 return jsonb_build_object('id',p_request,'status','pending','table_number',s.table_number,'total',q->'total');
END $fn$;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION private.hw53_join_table(p_qr uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE s public.sala_table_sessions; t uuid; n text;
BEGIN
 select table_number into n from private.hw53_qr_registry where qr_key=p_qr;
 if not found then raise exception 'Table unavailable' using errcode='22023';end if;
 select * into s from public.sala_table_sessions where table_number=n and closed_at is null for update;
 if not found then raise exception 'Table unavailable' using errcode='22023';end if;
 perform private.hw53_assert_unfrozen(s.id);
 if exists(select 1 from public.sala_payments where session_id=s.id) then raise exception 'Payment already registered: contact Sala' using errcode='22023';end if;
 select token into t from private.hw53_table_access where session_id=s.id;
 if t is null then raise exception 'Table unavailable' using errcode='22023';end if;
 return jsonb_build_object('table_number',s.table_number,'session_id',s.id,'access',t);
END $fn$;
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
end $function$;
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION private.sala_register_payment_core(p_session uuid, p_request uuid, p_amount bigint, p_method text, p_expected_total bigint, p_expected_paid bigint, p_person integer, p_roman_plan uuid)
 RETURNS sala_payments
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s public.sala_table_sessions; r public.sala_payments; b jsonb; reservation private.hw53_checkout_reservations;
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
select * into reservation from private.hw53_checkout_reservations where request_id=p_request and state='reserved' for update;
if not found or reservation.session_id is distinct from p_session or reservation.actor_id is distinct from auth.uid() or reservation.amount_cents is distinct from p_amount or reservation.method is distinct from p_method or reservation.person_number is distinct from p_person or reservation.expected_total is distinct from p_expected_total or reservation.expected_paid is distinct from p_expected_paid or p_roman_plan is not null then raise exception 'Matching checkout reservation required' using errcode='22023';end if;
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
update private.hw53_checkout_reservations set state='recorded',resolved_at=now(),resolved_by=auth.uid() where request_id=p_request;
return r;
end $function$;
