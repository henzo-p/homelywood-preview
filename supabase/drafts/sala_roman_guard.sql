alter table public.sala_roman_plans add column cancelled_at timestamptz, add column cancelled_by uuid references public.profiles(id);
alter table public.sala_roman_plans drop constraint sala_roman_plans_session_id_key;
create unique index sala_one_active_roman_plan on public.sala_roman_plans(session_id) where cancelled_at is null;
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
revoke all on function private.sala_register_payment_core(uuid,uuid,bigint,text,bigint,bigint,integer,uuid) from public,anon,authenticated;
create or replace function private.sala_register_allocated_payment(p_session uuid,p_request uuid,p_amount bigint,p_method text,p_expected_total bigint,p_expected_paid bigint,p_person integer) returns public.sala_payments language sql security definer set search_path='' as $$select private.sala_register_payment_core(p_session,p_request,p_amount,p_method,p_expected_total,p_expected_paid,p_person,null)$$;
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
create function private.sala_cancel_roman_plan(p_plan uuid) returns void language plpgsql security definer set search_path='' as $$
declare s public.sala_table_sessions; plan public.sala_roman_plans;
begin
if auth.uid() is null or not public.staff_has_operation_access('cash','view_orders') or not public.staff_has_operation_access('cash','register_payment') then raise exception 'Permission denied' using errcode='42501';end if;
select * into plan from public.sala_roman_plans where id=p_plan;
select * into s from public.sala_table_sessions where id=plan.session_id and closed_at is null for update;
if s.id is null then raise exception 'Session unavailable';end if;
if exists(select 1 from public.sala_roman_shares where plan_id=p_plan and payment_id is not null) then raise exception 'Paid shares: accounting adjustment required';end if;
update public.sala_roman_plans set cancelled_at=now(),cancelled_by=auth.uid() where id=p_plan and cancelled_at is null;
end $$;
revoke all on function private.sala_cancel_roman_plan(uuid) from public,anon,authenticated;
grant execute on function private.sala_cancel_roman_plan(uuid) to authenticated;
create function public.sala_cancel_roman_plan(p_plan uuid) returns void language sql security invoker set search_path='' as $$select private.sala_cancel_roman_plan(p_plan)$$;
revoke all on function public.sala_cancel_roman_plan(uuid) from public,anon,authenticated;
grant execute on function public.sala_cancel_roman_plan(uuid) to authenticated;