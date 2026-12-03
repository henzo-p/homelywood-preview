-- Candidate only. Apply after checkout-freeze and coordinated counter/department migrations.
-- Existing Roman tables and common ledger retained; no new payment system.
ALTER TABLE private.hw53_checkout_reservations ADD COLUMN roman_plan uuid REFERENCES public.sala_roman_plans(id), ADD COLUMN roman_person integer;
ALTER TABLE private.hw53_checkout_reservations ADD CONSTRAINT hw53_roman_reservation_pair CHECK ((roman_plan IS NULL AND roman_person IS NULL) OR (roman_plan IS NOT NULL AND roman_person BETWEEN 1 AND 60 AND roman_person IS NOT NULL AND person_number IS NULL));
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION private.hw53_reserve_payment(p_session uuid,p_request uuid,p_amount bigint,p_method text,p_expected_total bigint,p_expected_paid bigint,p_person integer) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE s public.sala_table_sessions; r private.hw53_checkout_reservations; b jsonb;
BEGIN
 if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') or not public.staff_has_operation_access('cash','register_payment') then raise exception 'Permission denied' using errcode='42501';end if;
 if p_request is null or p_amount is null or p_amount<=0 or p_method not in ('cash','pos') or p_method is null or p_expected_total is null or p_expected_paid is null then raise exception 'Invalid payment' using errcode='22023';end if;
 select * into s from public.sala_table_sessions where id=p_session for update;
 if not found then raise exception 'Session unavailable' using errcode='22023';end if;
 select * into r from private.hw53_checkout_reservations where request_id=p_request;
 if found then
  if r.session_id is distinct from p_session or r.actor_id is distinct from auth.uid() or r.amount_cents is distinct from p_amount or r.method is distinct from p_method or r.person_number is distinct from p_person or r.expected_total is distinct from p_expected_total or r.expected_paid is distinct from p_expected_paid or r.roman_plan is not null then raise exception 'Request identifier already used' using errcode='22023';end if;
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
CREATE FUNCTION private.hw53_reserve_roman(p_session uuid,p_request uuid,p_amount bigint,p_method text,p_expected_total bigint,p_expected_paid bigint,p_roman_plan uuid,p_roman_person integer) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE s public.sala_table_sessions; r private.hw53_checkout_reservations; b jsonb; p_person integer:=NULL; plan public.sala_roman_plans; share public.sala_roman_shares; expected bigint;
BEGIN
 if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') or not public.staff_has_operation_access('cash','register_payment') then raise exception 'Permission denied' using errcode='42501';end if;
 if p_request is null or p_amount is null or p_amount<=0 or p_method not in ('cash','pos') or p_method is null or p_expected_total is null or p_expected_paid is null then raise exception 'Invalid payment' using errcode='22023';end if;
 select * into s from public.sala_table_sessions where id=p_session for update;
 if not found then raise exception 'Session unavailable' using errcode='22023';end if;
 select * into r from private.hw53_checkout_reservations where request_id=p_request;
 if found then
  if r.session_id is distinct from p_session or r.actor_id is distinct from auth.uid() or r.amount_cents is distinct from p_amount or r.method is distinct from p_method or r.person_number is distinct from p_person or r.expected_total is distinct from p_expected_total or r.expected_paid is distinct from p_expected_paid or r.roman_plan is distinct from p_roman_plan or r.roman_person is distinct from p_roman_person then raise exception 'Request identifier already used' using errcode='22023';end if;
  return jsonb_build_object('request_id',r.request_id,'state',r.state,'amount_cents',r.amount_cents);
 end if;
 if s.closed_at is not null then raise exception 'Session closed' using errcode='22023';end if;
 perform private.hw53_assert_unfrozen(p_session);
 if exists(select 1 from private.hw53_dine_requests where session_id=p_session and status='pending') then raise exception 'Pending customer requests: resolve in Sala' using errcode='22023';end if;
 select * into plan from public.sala_roman_plans where id=p_roman_plan and session_id=p_session and cancelled_at is null;
 if not found then raise exception 'Roman plan unavailable' using errcode='22023';end if;
 select * into share from public.sala_roman_shares where plan_id=p_roman_plan and person_number=p_roman_person for update;
 if not found or share.payment_id is not null or share.amount_cents is distinct from p_amount then raise exception 'Roman share unavailable' using errcode='22023';end if;
 select plan.paid_before_cents+coalesce(sum(amount_cents) filter(where payment_id is not null),0) into expected from public.sala_roman_shares where plan_id=p_roman_plan;
 if expected is distinct from p_expected_paid or plan.total_cents+plan.paid_before_cents is distinct from p_expected_total then raise exception 'Roman plan changed' using errcode='40001';end if;
 b:=private.sala_payment_summary(p_session);
 if (b->>'reconciliation_required')::boolean or not coalesce((b->>'payment_enabled')::boolean,false) then raise exception 'Payment disabled' using errcode='22023';end if;
 if (b->>'total_cents')::bigint is distinct from p_expected_total or (b->>'paid_cents')::bigint is distinct from p_expected_paid then raise exception 'Bill changed' using errcode='40001';end if;
 if p_amount>(b->>'remaining_cents')::bigint then raise exception 'Amount exceeds balance' using errcode='22023';end if;
 if p_person is not null and (p_person<1 or p_person>s.covers or not exists(select 1 from jsonb_array_elements(b->'people') x where (x->>'person')::integer=p_person and (x->>'remaining_cents')::bigint>=p_amount)) then raise exception 'Amount exceeds person balance' using errcode='22023';end if;
 insert into private.hw53_checkout_reservations(request_id,session_id,actor_id,amount_cents,method,person_number,expected_total,expected_paid,roman_plan,roman_person) values(p_request,p_session,auth.uid(),p_amount,p_method,p_person,p_expected_total,p_expected_paid,p_roman_plan,p_roman_person) returning * into r;
 return jsonb_build_object('request_id',r.request_id,'state',r.state,'amount_cents',r.amount_cents);
END $fn$;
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
if not found or reservation.session_id is distinct from p_session or reservation.actor_id is distinct from auth.uid() or reservation.amount_cents is distinct from p_amount or reservation.method is distinct from p_method or reservation.person_number is distinct from p_person or reservation.expected_total is distinct from p_expected_total or reservation.expected_paid is distinct from p_expected_paid or reservation.roman_plan is distinct from p_roman_plan then raise exception 'Matching checkout reservation required' using errcode='22023';end if;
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
-- HW53 STATEMENT --
CREATE OR REPLACE FUNCTION private.hw53_checkout_status(p_session uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE r private.hw53_checkout_reservations;
BEGIN
 if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') then raise exception 'Permission denied' using errcode='42501';end if;
 select * into r from private.hw53_checkout_reservations where session_id=p_session and state='reserved';
 if not found then return jsonb_build_object('reserved',false);end if;
 return jsonb_build_object('reserved',true,'mine',r.actor_id=auth.uid(),'request_id',case when r.actor_id=auth.uid() or public.is_homelywood_admin() then r.request_id else null end,'amount_cents',r.amount_cents,'method',r.method,'person_number',r.person_number,'expected_total',r.expected_total,'expected_paid',r.expected_paid,'roman_plan',r.roman_plan,'roman_person',r.roman_person,'created_at',r.created_at);
END $fn$;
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
 if exists(select 1 from private.hw53_dine_requests where session_id=s.id and status='pending') then raise exception 'Pending customer requests: resolve in Sala' using errcode='22023';end if;
 if exists(select 1 from public.sala_roman_plans where session_id=s.id and cancelled_at is null) then raise exception 'Roman plan already exists' using errcode='22023';end if;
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
 if r.request_id=p_request and r.method=p_method and r.actor_id=auth.uid() then return r;end if;
 raise exception 'Share already paid';end if;
 b:=private.sala_payment_summary(s.id);
 select plan.paid_before_cents+coalesce(sum(amount_cents) filter(where payment_id is not null),0) into expected from public.sala_roman_shares where plan_id=p_plan;
 if (b->>'paid_cents')::bigint<>expected or (b->>'total_cents')::bigint<>plan.total_cents+plan.paid_before_cents then raise exception 'Roman plan no longer matches bill' using errcode='40001';end if;
 select * into r from private.sala_register_payment_core(s.id,p_request,share.amount_cents,p_method,(b->>'total_cents')::bigint,expected,null,p_plan);
 if exists(select 1 from public.sala_roman_shares where payment_id=r.id) then raise exception 'Payment already allocated';end if;
 update public.sala_roman_shares set payment_id=r.id where plan_id=p_plan and person_number=p_person;
 return r;
end $function$;
-- HW53 STATEMENT --
CREATE FUNCTION public.hw53_reserve_roman(p_session uuid,p_request uuid,p_amount bigint,p_method text,p_expected_total bigint,p_expected_paid bigint,p_roman_plan uuid,p_roman_person integer) RETURNS jsonb
LANGUAGE sql SET search_path TO '' AS $fn$ SELECT private.hw53_reserve_roman(p_session,p_request,p_amount,p_method,p_expected_total,p_expected_paid,p_roman_plan,p_roman_person) $fn$;
REVOKE ALL ON FUNCTION private.hw53_reserve_roman(uuid,uuid,bigint,text,bigint,bigint,uuid,integer),public.hw53_reserve_roman(uuid,uuid,bigint,text,bigint,bigint,uuid,integer) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION private.hw53_reserve_roman(uuid,uuid,bigint,text,bigint,bigint,uuid,integer),public.hw53_reserve_roman(uuid,uuid,bigint,text,bigint,bigint,uuid,integer) TO authenticated;
-- HW53 STATEMENT --
-- Freeze the plan's amount even between share payments. Session row is the common lock.
CREATE FUNCTION private.hw53_assert_no_roman_plan(p_session uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
BEGIN
 PERFORM 1 FROM public.sala_table_sessions WHERE id=p_session FOR UPDATE;
 IF EXISTS(SELECT 1 FROM public.sala_roman_plans WHERE session_id=p_session AND cancelled_at IS NULL) THEN
  RAISE EXCEPTION 'Roman plan active: cancel unpaid plan before changing bill' USING errcode='22023';
 END IF;
END $fn$;
REVOKE ALL ON FUNCTION private.hw53_assert_no_roman_plan(uuid) FROM PUBLIC,anon,authenticated,service_role;
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_roman_guard_session() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
BEGIN
 IF NEW.covers IS DISTINCT FROM OLD.covers THEN PERFORM private.hw53_assert_no_roman_plan(OLD.id);END IF;
 RETURN NEW;
END $fn$;
CREATE TRIGGER hw53_roman_guard_session BEFORE UPDATE ON public.sala_table_sessions FOR EACH ROW EXECUTE FUNCTION private.hw53_roman_guard_session();
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_roman_guard_link() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
BEGIN
 IF TG_OP<>'INSERT' THEN PERFORM private.hw53_assert_no_roman_plan(OLD.session_id);END IF;
 IF TG_OP<>'DELETE' THEN PERFORM private.hw53_assert_no_roman_plan(NEW.session_id);END IF;
 IF TG_OP='DELETE' THEN RETURN OLD;ELSE RETURN NEW;END IF;
END $fn$;
CREATE TRIGGER hw53_roman_guard_link BEFORE INSERT OR UPDATE OR DELETE ON public.sala_session_orders FOR EACH ROW EXECUTE FUNCTION private.hw53_roman_guard_link();
CREATE TRIGGER hw53_roman_guard_cover BEFORE INSERT OR UPDATE OR DELETE ON public.sala_cover_selection FOR EACH ROW EXECUTE FUNCTION private.hw53_roman_guard_link();
CREATE TRIGGER hw53_roman_guard_assignment BEFORE INSERT OR UPDATE OR DELETE ON public.sala_item_assignments FOR EACH ROW EXECUTE FUNCTION private.hw53_roman_guard_link();
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_roman_guard_order() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE sid uuid;
BEGIN
 IF NEW.total IS DISTINCT FROM OLD.total OR NEW.cover_charge IS DISTINCT FROM OLD.cover_charge OR (NEW.status='cancelled' AND OLD.status IS DISTINCT FROM NEW.status) THEN
  SELECT session_id INTO sid FROM public.sala_session_orders WHERE order_id=OLD.id;
  IF sid IS NOT NULL THEN PERFORM private.hw53_assert_no_roman_plan(sid);END IF;
 END IF;
 RETURN NEW;
END $fn$;
CREATE TRIGGER hw53_roman_guard_order BEFORE UPDATE ON public.orders FOR EACH ROW EXECUTE FUNCTION private.hw53_roman_guard_order();
-- HW53 STATEMENT --
CREATE FUNCTION private.hw53_roman_guard_request() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
BEGIN
 IF NEW.status='pending' THEN PERFORM private.hw53_assert_no_roman_plan(NEW.session_id);END IF;
 RETURN NEW;
END $fn$;
CREATE TRIGGER hw53_roman_guard_request BEFORE INSERT ON private.hw53_dine_requests FOR EACH ROW EXECUTE FUNCTION private.hw53_roman_guard_request();
REVOKE ALL ON FUNCTION private.hw53_roman_guard_session(),private.hw53_roman_guard_link(),private.hw53_roman_guard_order(),private.hw53_roman_guard_request() FROM PUBLIC,anon,authenticated,service_role;
-- Release gates: real transactional tests; validate all direct mutation privileges and lock ordering.
-- No Roman plan for counter (zero covers means no eligible participants).
-- Existing generic ledger records Roman shares as general payments, with exact share link in sala_roman_shares.
