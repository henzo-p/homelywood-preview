alter table public.sala_payments add column person_number integer check(person_number between 1 and 60);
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
return b||jsonb_build_object('paid_cents',paid,'remaining_cents',greatest(total-paid,0),'overpaid_cents',greatest(paid-total,0),'payment_enabled', (b->>'closed_at') is null and not (b->>'reconciliation_required')::boolean and total>paid and public.staff_has_operation_access('cash','view_orders') and public.staff_has_operation_access('cash','register_payment'));
end $function$;
CREATE OR REPLACE FUNCTION private.sala_register_allocated_payment(p_session uuid, p_request uuid, p_amount bigint, p_method text, p_expected_total bigint, p_expected_paid bigint, p_person integer)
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
revoke all on function private.sala_register_allocated_payment(uuid,uuid,bigint,text,bigint,bigint,integer) from public,anon,authenticated;
grant execute on function private.sala_register_allocated_payment(uuid,uuid,bigint,text,bigint,bigint,integer) to authenticated;
create or replace function private.sala_register_payment(p_session uuid,p_request uuid,p_amount bigint,p_method text,p_expected_total bigint,p_expected_paid bigint) returns public.sala_payments language sql security definer set search_path='' as $$select private.sala_register_allocated_payment(p_session,p_request,p_amount,p_method,p_expected_total,p_expected_paid,null)$$;
create function public.sala_register_allocated_payment(p_session uuid,p_request uuid,p_amount bigint,p_method text,p_expected_total bigint,p_expected_paid bigint,p_person integer) returns public.sala_payments language sql security invoker set search_path='' as $$select private.sala_register_allocated_payment(p_session,p_request,p_amount,p_method,p_expected_total,p_expected_paid,p_person)$$;
revoke all on function public.sala_register_allocated_payment(uuid,uuid,bigint,text,bigint,bigint,integer) from public,anon,authenticated;
grant execute on function public.sala_register_allocated_payment(uuid,uuid,bigint,text,bigint,bigint,integer) to authenticated;